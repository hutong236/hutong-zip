import Foundation

public protocol TaskStore: Sendable {
    func save(task: ArchiveTaskRecord) throws
    func update(task: ArchiveTaskRecord) throws
    func appendLog(taskID: UUID, entry: TaskLogEntry) throws
    func clearLogs(taskID: UUID) throws
    func deleteTask(taskID: UUID) throws
    func recentTasks(limit: Int) throws -> [ArchiveTaskRecord]
    func logs(taskID: UUID) throws -> [TaskLogEntry]
    func task(id: UUID) throws -> ArchiveTaskRecord?
}
