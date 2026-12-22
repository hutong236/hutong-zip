import Foundation

public actor TaskOrchestrator {
    private let service: ArchiveServiceProtocol
    private let taskStore: TaskStore

    private var cancellationTokens: [UUID: CancellationToken] = [:]
    private var queue: [UUID] = []
    private var outputs: [UUID: String] = [:]
    public func setPaused(_ paused: Bool, id: UUID) -> Bool {
        cancellationTokens[id]?.setPaused(paused) ?? false
    }
    public func ownedIDs() -> Set<UUID> { Set(cancellationTokens.keys) }
    private var runtimeTasks: [UUID: Task<Void, Never>] = [:]

    public init(service: ArchiveServiceProtocol, taskStore: TaskStore) {
        self.service = service
        self.taskStore = taskStore
    }

    @discardableResult
    public func submit(request original: ArchiveTaskRequest, id: UUID = UUID()) throws -> UUID {
        if try taskStore.task(id: id) != nil { return id }
        let request = try original.prepared(reserved: Set(outputs.values))
        var persisted = request.copy(redact: true)
        persisted.ownerPID = ProcessInfo.processInfo.processIdentifier
        var record = ArchiveTaskRecord(id: id, operation: request.operation, request: persisted)
        if request.password != nil { record.commandSummary = "password-required" }
        try taskStore.save(task: record)
        try taskStore.appendLog(taskID: record.id, entry: TaskLogEntry(
            message: "任务已创建：\(taskReadableTitle(request))；输入 \(inputSummary(request.inputPaths))；输出 \(request.outputPath)"
        ))

        if request.operation == .compress { outputs[id] = request.resultURL.path }
        let token = CancellationToken()
        cancellationTokens[record.id] = token

        queue.append(id)
        let runtime = Task.detached(priority: .userInitiated) { [self] in
            await self.run(taskID: id, token: token, request: request)
        }
        runtimeTasks[record.id] = runtime
        return record.id
    }

    public func cancel(taskID: UUID) async throws {
        if let token = cancellationTokens[taskID] {
            token.cancel()
            await runtimeTasks[taskID]?.value
            return
        }
        if let owner = try taskStore.task(id: taskID)?.request.ownerPID, owner > 0,
           owner != ProcessInfo.processInfo.processIdentifier, kill(owner, 0) == 0 || errno == EPERM {
            throw ArchiveError(code: .engineFailure, message: "请在启动任务的程序中取消。")
        }
        try markCanceledIfNeeded(taskID: taskID, message: "任务被用户取消。")
    }

    @discardableResult
    public func retry(taskID: UUID) async throws -> UUID {
        guard let record = try taskStore.task(id: taskID) else {
            throw ArchiveError(code: .engineFailure, message: "任务不存在，无法重试。")
        }
        guard record.state == .failed || record.state == .canceled else {
            throw ArchiveError(code: .engineFailure, message: "仅失败或取消任务可重试。")
        }
        guard record.commandSummary != "password-required" else {
            throw ArchiveError(code: .wrongPassword, message: "请重新输入密码。")
        }
        return try submit(request: record.request)
    }

    public func recentTasks(limit: Int = 20) throws -> [ArchiveTaskRecord] {
        try taskStore.recentTasks(limit: limit)
    }

    public func taskLogs(taskID: UUID) throws -> [TaskLogEntry] {
        try taskStore.logs(taskID: taskID)
    }

    public func clearTaskLogs(taskID: UUID) throws {
        try taskStore.clearLogs(taskID: taskID)
    }

    public func removeTask(taskID: UUID) throws {
        guard let record = try taskStore.task(id: taskID) else {
            return
        }
        if record.state == .running || record.state == .pending {
            throw ArchiveError(code: .engineFailure, message: "运行中的任务不能清空，请先取消。")
        }
        cancellationTokens[taskID] = nil
        runtimeTasks[taskID] = nil
        outputs[taskID] = nil
        queue.removeAll { $0 == taskID }
        try taskStore.deleteTask(taskID: taskID)
    }

    @discardableResult
    public func recoverOrphanedTasks(updatedBefore cutoff: Date) throws -> Int {
        let records = try taskStore.recentTasks(limit: 10_000)
        var recoveredCount = 0

        for record in records {
            guard record.state == .pending || record.state == .running else {
                continue
            }
            guard record.updatedAt <= cutoff else {
                continue
            }
            if cancellationTokens[record.id] != nil || runtimeTasks[record.id] != nil {
                continue
            }
            if let owner = record.request.ownerPID, owner > 0, kill(owner, 0) == 0 || errno == EPERM { continue }
            try markCanceledIfNeeded(
                taskID: record.id,
                message: "检测到遗留运行任务，已自动标记为已取消。"
            )
            recoveredCount += 1
        }

        return recoveredCount
    }

    private func run(taskID: UUID, token: CancellationToken, request: ArchiveTaskRequest) async {
        do {
            while runtimeTasks.count > 2 && !token.isCancelled &&
                  !queue.prefix(2).contains(taskID) {
                try await Task.sleep(nanoseconds: 150_000_000)
            }
            if token.isCancelled { try markCanceledIfNeeded(taskID: taskID, message: "已取消"); cleanup(taskID: taskID); return }
            try await transition(taskID: taskID, to: .running, message: "任务开始执行：\(taskReadableTitle(request))")
            let service = self.service

            let orchestrator = self
            let result = try await Task.detached(priority: .userInitiated) {
                try service.execute(
                    request: request,
                    progress: { value in
                        Task {
                            await orchestrator.updateProgress(taskID: taskID, progress: value)
                        }
                    },
                    token: token
                )
            }.value

            if token.isCancelled {
                try await transition(taskID: taskID, to: .canceled, message: "任务已取消。")
            } else {
                try await completeSuccess(taskID: taskID, commandSummary: result.commandSummary)
            }
        } catch let error as ArchiveError {
            do {
                if token.isCancelled {
                    try await transition(taskID: taskID, to: .canceled, message: "任务已取消。")
                } else {
                    try await completeFailure(taskID: taskID, error: error)
                }
            } catch {
                // keep runtime loop resilient; no-op on storage failures
            }
        } catch {
            do {
                try await completeFailure(
                    taskID: taskID,
                    error: ArchiveError(code: .engineFailure, message: error.localizedDescription)
                )
            } catch {
                // keep runtime loop resilient; no-op on storage failures
            }
        }

        cleanup(taskID: taskID)
    }

    private func fetchTask(taskID: UUID) throws -> ArchiveTaskRecord {
        guard let record = try taskStore.task(id: taskID) else {
            throw ArchiveError(code: .engineFailure, message: "任务不存在。")
        }
        return record
    }

    private func updateProgress(taskID: UUID, progress: Double) async {
        do {
            guard var record = try taskStore.task(id: taskID) else {
                return
            }
            guard record.state == .running else {
                return
            }
            record.progress = min(max(progress, 0), 1)
            record.updatedAt = Date()
            try taskStore.update(task: record)
        } catch {
            // ignore transient progress persistence failures
        }
    }

    private func transition(taskID: UUID, to nextState: TaskState, message: String) async throws {
        var record = try fetchTask(taskID: taskID)
        guard record.state != nextState else {
            return
        }
        guard record.state.canTransition(to: nextState) else {
            throw ArchiveError(
                code: .engineFailure,
                message: "非法状态迁移: \(record.state.rawValue) -> \(nextState.rawValue)"
            )
        }

        record.state = nextState
        if nextState == .running {
            record.progress = 0
        }
        if nextState == .canceled || nextState == .failed || nextState == .success {
            record.progress = min(max(record.progress, 0), 1)
        }
        record.updatedAt = Date()
        try taskStore.update(task: record)
        try taskStore.appendLog(taskID: taskID, entry: TaskLogEntry(message: message))
    }

    private func completeSuccess(taskID: UUID, commandSummary: String) async throws {
        var record = try fetchTask(taskID: taskID)
        guard record.state.canTransition(to: .success) || record.state == .success else {
            return
        }
        record.state = .success
        record.progress = 1
        record.commandSummary = commandSummary
        record.error = nil
        record.updatedAt = Date()
        try taskStore.update(task: record)
        try taskStore.appendLog(
            taskID: taskID,
            entry: TaskLogEntry(
                message: "任务执行成功：\(taskReadableTitle(record.request))；输出 \(record.request.outputPath)"
            )
        )
    }

    private func completeFailure(taskID: UUID, error: ArchiveError) async throws {
        var record = try fetchTask(taskID: taskID)
        guard record.state.canTransition(to: .failed) || record.state == .failed else {
            return
        }
        record.state = .failed
        record.error = error
        record.updatedAt = Date()
        try taskStore.update(task: record)
        try taskStore.appendLog(
            taskID: taskID,
            entry: TaskLogEntry(
                message: "任务失败：\(taskReadableTitle(record.request))；[\(error.code.rawValue)] \(error.message)"
            )
        )
    }

    private func cleanup(taskID: UUID) {
        cancellationTokens[taskID] = nil
        runtimeTasks[taskID] = nil
        outputs[taskID] = nil
        queue.removeAll { $0 == taskID }
    }

    private func markCanceledIfNeeded(taskID: UUID, message: String) throws {
        guard var record = try taskStore.task(id: taskID) else {
            return
        }
        guard record.state == .pending || record.state == .running else {
            return
        }
        guard record.state.canTransition(to: .canceled) else {
            return
        }

        record.state = .canceled
        record.updatedAt = Date()
        try taskStore.update(task: record)
        try taskStore.appendLog(taskID: taskID, entry: TaskLogEntry(message: message))
    }

    private func taskReadableTitle(_ request: ArchiveTaskRequest) -> String {
        switch request.operation {
        case .compress:
            let format = request.format?.rawValue ?? "zip"
            let name: String
            if let archiveName = request.archiveName?.trimmingCharacters(in: .whitespacesAndNewlines), !archiveName.isEmpty {
                name = archiveName
            } else if let first = request.inputPaths.first, request.inputPaths.count == 1 {
                name = URL(fileURLWithPath: first).deletingPathExtension().lastPathComponent
            } else {
                name = "多文件归档(\(request.inputPaths.count)项)"
            }
            return "压缩 \(name).\(format)"

        case .extract:
            if let first = request.inputPaths.first {
                return "解压 \(URL(fileURLWithPath: first).lastPathComponent)"
            }
            return "解压任务"
        }
    }

    private func inputSummary(_ inputPaths: [String]) -> String {
        if inputPaths.isEmpty {
            return "无"
        }
        let names = inputPaths.map { URL(fileURLWithPath: $0).lastPathComponent }
        if names.count <= 2 {
            return names.joined(separator: ", ")
        }
        return "\(names[0]), \(names[1]) 等 \(names.count) 项"
    }
}
