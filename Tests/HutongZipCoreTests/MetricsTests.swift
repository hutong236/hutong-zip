import Foundation
import Testing
@testable import HutongZipCore

struct MetricsTests {
    @Test func calculateBasicRates() {
        let now = Date()
        var successTask = ArchiveTaskRecord(
            id: UUID(),
            operation: .compress,
            request: ArchiveTaskRequest(operation: .compress, format: .zip, inputPaths: ["/tmp/a"], outputPath: "/tmp")
        )
        successTask.state = .success
        successTask.createdAt = now
        successTask.updatedAt = now.addingTimeInterval(10)

        var failedTask = ArchiveTaskRecord(
            id: UUID(),
            operation: .extract,
            request: ArchiveTaskRequest(operation: .extract, inputPaths: ["/tmp/a.zip"], outputPath: "/tmp")
        )
        failedTask.state = .failed

        let snapshot = TaskMetricsCalculator.from(tasks: [successTask, failedTask])

        #expect(snapshot.total == 2)
        #expect(snapshot.success == 1)
        #expect(snapshot.failed == 1)
        #expect(snapshot.successRate == 0.5)
        #expect(snapshot.medianFirstCompletionSeconds == 10)
    }
}
