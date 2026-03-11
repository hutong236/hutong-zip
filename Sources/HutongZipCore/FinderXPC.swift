import Foundation

@objc public protocol FinderTaskXPCProtocol {
    func submitTask(_ payload: Data, withReply reply: @escaping (String?, String?) -> Void)
    func recentTasks(_ limit: Int, withReply reply: @escaping (Data?, String?) -> Void)
}

public struct FinderXPCSubmission: Codable, Sendable {
    public let action: FinderContextAction
    public let selectedPaths: [String]
    public let destinationPath: String?

    public init(action: FinderContextAction, selectedPaths: [String], destinationPath: String? = nil) {
        self.action = action
        self.selectedPaths = selectedPaths
        self.destinationPath = destinationPath
    }
}

public final class FinderTaskXPCBridge: NSObject, FinderTaskXPCProtocol, @unchecked Sendable {
    private let orchestrator: TaskOrchestrator
    private let settingsStore: SettingsStore

    public init(orchestrator: TaskOrchestrator, settingsStore: SettingsStore) {
        self.orchestrator = orchestrator
        self.settingsStore = settingsStore
    }

    public func submitTask(_ payload: Data, withReply reply: @escaping (String?, String?) -> Void) {
        let replyBox = StringReplyBox(reply)
        do {
            let submission = try JSONDecoder().decode(FinderXPCSubmission.self, from: payload)
            let settings = try settingsStore.load()
            let request = try EntrypointRequestFactory.requestForFinderInvocation(
                FinderInvocation(
                    action: submission.action,
                    selectedPaths: submission.selectedPaths,
                    destinationPath: submission.destinationPath
                ),
                settings: settings
            )
            let orchestrator = self.orchestrator
            Task.detached {
                do {
                    let taskID = try await orchestrator.submit(request: request)
                    replyBox.call(taskID.uuidString, nil)
                } catch {
                    replyBox.call(nil, String(describing: error))
                }
            }
        } catch {
            replyBox.call(nil, String(describing: error))
        }
    }

    public func recentTasks(_ limit: Int, withReply reply: @escaping (Data?, String?) -> Void) {
        let replyBox = DataReplyBox(reply)
        let orchestrator = self.orchestrator
        Task.detached {
            do {
                let tasks = try await orchestrator.recentTasks(limit: max(limit, 1))
                let payload = try JSONEncoder().encode(tasks)
                replyBox.call(payload, nil)
            } catch {
                replyBox.call(nil, String(describing: error))
            }
        }
    }
}

private final class StringReplyBox: @unchecked Sendable {
    private let closure: (String?, String?) -> Void

    init(_ closure: @escaping (String?, String?) -> Void) {
        self.closure = closure
    }

    func call(_ value: String?, _ error: String?) {
        closure(value, error)
    }
}

private final class DataReplyBox: @unchecked Sendable {
    private let closure: (Data?, String?) -> Void

    init(_ closure: @escaping (Data?, String?) -> Void) {
        self.closure = closure
    }

    func call(_ data: Data?, _ error: String?) {
        closure(data, error)
    }
}

public final class FinderXPCServer: NSObject, NSXPCListenerDelegate {
    private let bridge: FinderTaskXPCBridge
    private let listener: NSXPCListener

    public init(bridge: FinderTaskXPCBridge, serviceName: String = AppGroupPaths.xpcServiceName()) {
        self.bridge = bridge
        self.listener = NSXPCListener(machServiceName: serviceName)
        super.init()
    }

    public func start() throws {
        listener.delegate = self
        listener.resume()
    }

    public func listener(_ listener: NSXPCListener, shouldAcceptNewConnection newConnection: NSXPCConnection) -> Bool {
        newConnection.exportedInterface = NSXPCInterface(with: FinderTaskXPCProtocol.self)
        newConnection.exportedObject = bridge
        newConnection.resume()
        return true
    }
}

public final class FinderXPCClient {
    private let serviceName: String
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public init(serviceName: String) {
        self.serviceName = serviceName
    }

    public convenience init() throws {
        self.init(serviceName: AppGroupPaths.xpcServiceName())
    }

    public func submit(_ submission: FinderXPCSubmission) async throws -> UUID {
        let payload = try encoder.encode(submission)
        return try await withConnection { proxy in
            try await withCheckedThrowingContinuation { continuation in
                proxy.submitTask(payload) { taskIDString, errorMessage in
                    if let errorMessage {
                        continuation.resume(throwing: ArchiveError(code: .engineFailure, message: errorMessage))
                        return
                    }
                    guard let taskIDString, let taskID = UUID(uuidString: taskIDString) else {
                        continuation.resume(throwing: ArchiveError(code: .engineFailure, message: "XPC reply missing task id."))
                        return
                    }
                    continuation.resume(returning: taskID)
                }
            }
        }
    }

    public func recentTasks(limit: Int = 20) async throws -> [ArchiveTaskRecord] {
        try await withConnection { proxy in
            try await withCheckedThrowingContinuation { continuation in
                proxy.recentTasks(limit) { payload, errorMessage in
                    if let errorMessage {
                        continuation.resume(throwing: ArchiveError(code: .engineFailure, message: errorMessage))
                        return
                    }
                    guard let payload else {
                        continuation.resume(returning: [])
                        return
                    }
                    do {
                        let tasks = try self.decoder.decode([ArchiveTaskRecord].self, from: payload)
                        continuation.resume(returning: tasks)
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        }
    }

    private func withConnection<T>(_ body: (FinderTaskXPCProtocol) async throws -> T) async throws -> T {
        let connection = NSXPCConnection(machServiceName: serviceName, options: [])
        connection.remoteObjectInterface = NSXPCInterface(with: FinderTaskXPCProtocol.self)
        connection.resume()
        defer { connection.invalidate() }

        let proxy = connection.remoteObjectProxyWithErrorHandler { error in
            // no-op; error handled in method continuation reply path
            _ = error
        }

        guard let typedProxy = proxy as? FinderTaskXPCProtocol else {
            throw ArchiveError(code: .engineFailure, message: "无法建立 Finder XPC 代理。")
        }
        return try await body(typedProxy)
    }
}
