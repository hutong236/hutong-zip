import Foundation

public protocol FinderTaskBridge: Sendable {
    func submit(invocation: FinderInvocation, settings: AppSettings) async throws -> UUID
}

public actor InProcessFinderTaskBridge: FinderTaskBridge {
    private let orchestrator: TaskOrchestrator

    public init(orchestrator: TaskOrchestrator) {
        self.orchestrator = orchestrator
    }

    public func submit(invocation: FinderInvocation, settings: AppSettings) async throws -> UUID {
        let request = try EntrypointRequestFactory.requestForFinderInvocation(invocation, settings: settings)
        return try await orchestrator.submit(request: request)
    }
}
