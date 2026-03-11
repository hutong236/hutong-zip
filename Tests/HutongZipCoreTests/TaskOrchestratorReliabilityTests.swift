import Foundation
import Testing
@testable import HutongZipCore

struct TaskOrchestratorReliabilityTests {
    @Test func taskFailureDoesNotBlockOtherTask() async throws {
        let store = try makeStore()
        let service = MockArchiveService { request, progress, _ in
            if request.inputPaths.contains(where: { $0.contains("fail") }) {
                throw ArchiveError(code: .engineFailure, message: "simulated failure")
            }
            progress(0.3)
            usleep(80_000)
            progress(1.0)
            return ArchiveExecutionResult(commandSummary: "ok", stderr: "", stdout: "")
        }

        let orchestrator = TaskOrchestrator(service: service, taskStore: store)

        let okRequest = ArchiveTaskRequest(
            operation: .compress,
            format: .zip,
            inputPaths: ["/tmp/ok"],
            outputPath: "/tmp"
        )
        let failRequest = ArchiveTaskRequest(
            operation: .compress,
            format: .zip,
            inputPaths: ["/tmp/fail"],
            outputPath: "/tmp"
        )

        let okID = try await orchestrator.submit(request: okRequest)
        let failID = try await orchestrator.submit(request: failRequest)

        let done = try await waitForTerminalStates(orchestrator: orchestrator, taskIDs: [okID, failID])
        #expect(done[okID] == .success)
        #expect(done[failID] == .failed)
    }

    @Test func orchestratorRemainsResponsiveDuringLongTask() async throws {
        let store = try makeStore()
        let service = MockArchiveService { _, progress, _ in
            for index in 1...35 {
                usleep(20_000)
                progress(Double(index) / 35.0)
            }
            return ArchiveExecutionResult(commandSummary: "long", stderr: "", stdout: "")
        }

        let orchestrator = TaskOrchestrator(service: service, taskStore: store)
        let request = ArchiveTaskRequest(
            operation: .compress,
            format: .zip,
            inputPaths: ["/tmp/1gb-placeholder"],
            outputPath: "/tmp"
        )

        _ = try await orchestrator.submit(request: request)
        let started = Date()
        var queryCount = 0

        while Date().timeIntervalSince(started) < 0.6 {
            _ = try await orchestrator.recentTasks(limit: 5)
            queryCount += 1
            try await Task.sleep(nanoseconds: 30_000_000)
        }

        #expect(queryCount >= 8)
    }

    @Test func clearTaskLogsRemovesPersistedLogs() async throws {
        let store = try makeStore()
        let service = MockArchiveService { _, progress, _ in
            progress(1.0)
            return ArchiveExecutionResult(commandSummary: "ok", stderr: "", stdout: "")
        }
        let orchestrator = TaskOrchestrator(service: service, taskStore: store)

        let request = ArchiveTaskRequest(
            operation: .compress,
            format: .zip,
            inputPaths: ["/tmp/demo-clear-log.txt"],
            outputPath: "/tmp"
        )
        let taskID = try await orchestrator.submit(request: request)
        _ = try await waitForTerminalStates(orchestrator: orchestrator, taskIDs: [taskID])

        let before = try await orchestrator.taskLogs(taskID: taskID)
        #expect(!before.isEmpty)

        try await orchestrator.clearTaskLogs(taskID: taskID)
        let after = try await orchestrator.taskLogs(taskID: taskID)
        #expect(after.isEmpty)
    }

    @Test func removeTaskDeletesTaskAndLogs() async throws {
        let store = try makeStore()
        let service = MockArchiveService { _, progress, _ in
            progress(1.0)
            return ArchiveExecutionResult(commandSummary: "ok", stderr: "", stdout: "")
        }
        let orchestrator = TaskOrchestrator(service: service, taskStore: store)

        let request = ArchiveTaskRequest(
            operation: .compress,
            format: .zip,
            inputPaths: ["/tmp/demo-remove-task.txt"],
            outputPath: "/tmp"
        )
        let taskID = try await orchestrator.submit(request: request)
        _ = try await waitForTerminalStates(orchestrator: orchestrator, taskIDs: [taskID])

        try await orchestrator.removeTask(taskID: taskID)

        let tasks = try await orchestrator.recentTasks(limit: 50)
        #expect(!tasks.contains(where: { $0.id == taskID }))
        let logs = try await orchestrator.taskLogs(taskID: taskID)
        #expect(logs.isEmpty)
    }

    @Test func cancelCanFinalizeOrphanedRunningRecordWithoutToken() async throws {
        let store = try makeStore()
        let request = ArchiveTaskRequest(
            operation: .extract,
            inputPaths: ["/tmp/orphan.7z"],
            outputPath: "/tmp/out"
        )
        var record = ArchiveTaskRecord(operation: request.operation, request: request)
        record.state = .running
        record.updatedAt = Date().addingTimeInterval(-600)
        try store.save(task: record)

        let service = MockArchiveService { _, _, _ in
            ArchiveExecutionResult(commandSummary: "unused", stderr: "", stdout: "")
        }
        let orchestrator = TaskOrchestrator(service: service, taskStore: store)

        try await orchestrator.cancel(taskID: record.id)

        let tasks = try await orchestrator.recentTasks(limit: 20)
        let latest = tasks.first(where: { $0.id == record.id })
        #expect(latest?.state == .canceled)
    }

    @Test func recoverOrphanedTasksOnlyTouchesRecordsOlderThanCutoff() async throws {
        let store = try makeStore()
        let request = ArchiveTaskRequest(
            operation: .extract,
            inputPaths: ["/tmp/recover.7z"],
            outputPath: "/tmp/out"
        )

        var stale = ArchiveTaskRecord(operation: request.operation, request: request)
        stale.state = .running
        stale.updatedAt = Date().addingTimeInterval(-120)
        try store.save(task: stale)

        var fresh = ArchiveTaskRecord(operation: request.operation, request: request)
        fresh.state = .running
        fresh.updatedAt = Date()
        try store.save(task: fresh)

        let service = MockArchiveService { _, _, _ in
            ArchiveExecutionResult(commandSummary: "unused", stderr: "", stdout: "")
        }
        let orchestrator = TaskOrchestrator(service: service, taskStore: store)

        let recovered = try await orchestrator.recoverOrphanedTasks(updatedBefore: Date().addingTimeInterval(-30))
        #expect(recovered == 1)

        let tasks = try await orchestrator.recentTasks(limit: 20)
        let staleState = tasks.first(where: { $0.id == stale.id })?.state
        let freshState = tasks.first(where: { $0.id == fresh.id })?.state
        #expect(staleState == .canceled)
        #expect(freshState == .running)
    }

    private func makeStore() throws -> SQLiteTaskStore {
        let dbURL = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("hutong-zip-test-\(UUID().uuidString).sqlite")
        return try SQLiteTaskStore(databasePath: dbURL.path)
    }

    private func waitForTerminalStates(
        orchestrator: TaskOrchestrator,
        taskIDs: [UUID],
        timeoutSeconds: TimeInterval = 4
    ) async throws -> [UUID: TaskState] {
        let deadline = Date().addingTimeInterval(timeoutSeconds)

        while Date() < deadline {
            let tasks = try await orchestrator.recentTasks(limit: 50)
            var states: [UUID: TaskState] = [:]
            for task in tasks where taskIDs.contains(task.id) {
                states[task.id] = task.state
            }

            if taskIDs.allSatisfy({
                if let state = states[$0] {
                    return state == .success || state == .failed || state == .canceled
                }
                return false
            }) {
                return states
            }

            try await Task.sleep(nanoseconds: 50_000_000)
        }

        throw ArchiveError(code: .engineFailure, message: "Timed out waiting for terminal states")
    }
}

private final class MockArchiveService: ArchiveServiceProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (ArchiveTaskRequest, @escaping @Sendable (Double) -> Void, CancellationToken?) throws -> ArchiveExecutionResult

    private let handler: Handler

    init(handler: @escaping Handler) {
        self.handler = handler
    }

    func execute(
        request: ArchiveTaskRequest,
        progress: @escaping @Sendable (Double) -> Void,
        token: CancellationToken?
    ) throws -> ArchiveExecutionResult {
        try handler(request, progress, token)
    }
}
