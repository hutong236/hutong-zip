import Foundation
import Testing
@testable import HutongZipCore

struct FinderBridgeTests {
    @Test func inProcessFinderBridgeSubmitsTrackableTask() async throws {
        let base = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("hutong-zip-finder-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let output = base.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let input = base.appendingPathComponent("demo.txt")
        try Data("hello".utf8).write(to: input)

        let store = try SQLiteTaskStore(databasePath: base.appendingPathComponent("tasks.sqlite").path)
        let service = MockBridgeArchiveService()
        let orchestrator = TaskOrchestrator(service: service, taskStore: store)
        let bridge = InProcessFinderTaskBridge(orchestrator: orchestrator)

        let settings = AppSettings(defaultOutputPath: output.path)
        let taskID = try await bridge.submit(
            invocation: FinderInvocation(
                action: .compressToZip,
                selectedPaths: [input.path],
                destinationPath: output.path
            ),
            settings: settings
        )

        let deadline = Date().addingTimeInterval(2.0)
        var finalState: TaskState?
        while Date() < deadline {
            let tasks = try await orchestrator.recentTasks(limit: 20)
            if let task = tasks.first(where: { $0.id == taskID }) {
                finalState = task.state
                if task.state == .success {
                    break
                }
            }
            try await Task.sleep(nanoseconds: 30_000_000)
        }

        #expect(finalState == .success)
    }

    @Test func finderXPCSubmissionIsCodable() throws {
        let payload = FinderXPCSubmission(
            action: .extractTo,
            selectedPaths: ["/tmp/a.7z"],
            destinationPath: "/tmp/out"
        )
        let data = try JSONEncoder().encode(payload)
        let decoded = try JSONDecoder().decode(FinderXPCSubmission.self, from: data)
        #expect(decoded.action == .extractTo)
        #expect(decoded.selectedPaths == ["/tmp/a.7z"])
        #expect(decoded.destinationPath == "/tmp/out")
    }
}

private final class MockBridgeArchiveService: ArchiveServiceProtocol, @unchecked Sendable {
    func execute(
        request: ArchiveTaskRequest,
        progress: @escaping @Sendable (Double) -> Void,
        token: CancellationToken?
    ) throws -> ArchiveExecutionResult {
        _ = request
        _ = token
        progress(0.4)
        usleep(30_000)
        progress(1.0)
        return ArchiveExecutionResult(commandSummary: "bridge-ok", stderr: "", stdout: "")
    }
}
