import Foundation

public struct TaskMetricsSnapshot: Sendable {
    public let total: Int
    public let success: Int
    public let failed: Int
    public let canceled: Int
    public let successRate: Double
    public let failureRate: Double
    public let cancellationRate: Double
    public let medianFirstCompletionSeconds: Double?

    public init(
        total: Int,
        success: Int,
        failed: Int,
        canceled: Int,
        successRate: Double,
        failureRate: Double,
        cancellationRate: Double,
        medianFirstCompletionSeconds: Double?
    ) {
        self.total = total
        self.success = success
        self.failed = failed
        self.canceled = canceled
        self.successRate = successRate
        self.failureRate = failureRate
        self.cancellationRate = cancellationRate
        self.medianFirstCompletionSeconds = medianFirstCompletionSeconds
    }
}

public enum TaskMetricsCalculator {
    public static func from(tasks: [ArchiveTaskRecord]) -> TaskMetricsSnapshot {
        let total = tasks.count
        let success = tasks.filter { $0.state == .success }.count
        let failed = tasks.filter { $0.state == .failed }.count
        let canceled = tasks.filter { $0.state == .canceled }.count

        let durations = tasks
            .filter { $0.state == .success }
            .map { max($0.updatedAt.timeIntervalSince($0.createdAt), 0) }
            .sorted()

        let median: Double?
        if durations.isEmpty {
            median = nil
        } else {
            let mid = durations.count / 2
            if durations.count % 2 == 0 {
                median = (durations[mid - 1] + durations[mid]) / 2
            } else {
                median = durations[mid]
            }
        }

        let totalDouble = max(Double(total), 1)
        return TaskMetricsSnapshot(
            total: total,
            success: success,
            failed: failed,
            canceled: canceled,
            successRate: Double(success) / totalDouble,
            failureRate: Double(failed) / totalDouble,
            cancellationRate: Double(canceled) / totalDouble,
            medianFirstCompletionSeconds: median
        )
    }
}
