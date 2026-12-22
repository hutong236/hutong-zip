import Foundation
import SQLite3

public final class SQLiteTaskStore: TaskStore, @unchecked Sendable {
    private let db: OpaquePointer
    private let queue = DispatchQueue(label: "hutongzip.sqlite.store")
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    private static let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    public init(databasePath: String) throws {
        var connection: OpaquePointer?
        if sqlite3_open(databasePath, &connection) != SQLITE_OK || connection == nil {
            throw ArchiveError(code: .engineFailure, message: "无法打开任务数据库。")
        }
        db = connection!
        sqlite3_busy_timeout(db, 3000)

        try execute(sql: """
        CREATE TABLE IF NOT EXISTS tasks (
            id TEXT PRIMARY KEY,
            operation TEXT NOT NULL,
            request_json TEXT NOT NULL,
            state TEXT NOT NULL,
            progress REAL NOT NULL,
            error_code TEXT,
            error_message TEXT,
            error_exit_code INTEGER,
            command_summary TEXT,
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL
        );
        """)

        try execute(sql: """
        CREATE TABLE IF NOT EXISTS task_logs (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            task_id TEXT NOT NULL,
            ts REAL NOT NULL,
            message TEXT NOT NULL
        );
        """)
    }

    deinit {
        sqlite3_close(db)
    }

    public func save(task: ArchiveTaskRecord) throws {
        try queue.sync {
            try upsert(task: task)
        }
    }

    public func update(task: ArchiveTaskRecord) throws {
        try queue.sync {
            try upsert(task: task)
        }
    }

    public func appendLog(taskID: UUID, entry: TaskLogEntry) throws {
        try queue.sync {
            let sql = "INSERT INTO task_logs (task_id, ts, message) VALUES (?, ?, ?);"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                throw ArchiveError(code: .engineFailure, message: "日志写入失败：prepare 失败。")
            }
            defer { sqlite3_finalize(stmt) }

            bindText(taskID.uuidString, to: 1, in: stmt)
            sqlite3_bind_double(stmt, 2, entry.timestamp.timeIntervalSince1970)
            bindText(entry.message, to: 3, in: stmt)

            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw ArchiveError(code: .engineFailure, message: "日志写入失败：执行失败。")
            }
        }
    }

    public func clearLogs(taskID: UUID) throws {
        try queue.sync {
            let sql = "DELETE FROM task_logs WHERE task_id = ?;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                throw ArchiveError(code: .engineFailure, message: "日志清空失败：prepare 失败。")
            }
            defer { sqlite3_finalize(stmt) }

            bindText(taskID.uuidString, to: 1, in: stmt)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw ArchiveError(code: .engineFailure, message: "日志清空失败：执行失败。")
            }
        }
    }

    public func deleteTask(taskID: UUID) throws {
        try queue.sync {
            try executeInTransaction {
                try deleteLogs(taskID: taskID)
                try deleteTaskRow(taskID: taskID)
            }
        }
    }

    public func recentTasks(limit: Int) throws -> [ArchiveTaskRecord] {
        try queue.sync {
            let sql = "SELECT id, operation, request_json, state, progress, error_code, error_message, error_exit_code, command_summary, created_at, updated_at FROM tasks ORDER BY updated_at DESC LIMIT ?;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                throw ArchiveError(code: .engineFailure, message: "任务查询失败：prepare 失败。")
            }
            defer { sqlite3_finalize(stmt) }

            sqlite3_bind_int(stmt, 1, Int32(max(limit, 1)))

            var records: [ArchiveTaskRecord] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let record = try decodeTask(from: stmt) {
                    records.append(record)
                }
            }
            return records
        }
    }

    public func logs(taskID: UUID) throws -> [TaskLogEntry] {
        try queue.sync {
            let sql = "SELECT ts, message FROM task_logs WHERE task_id = ? ORDER BY ts ASC;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                throw ArchiveError(code: .engineFailure, message: "日志查询失败：prepare 失败。")
            }
            defer { sqlite3_finalize(stmt) }

            bindText(taskID.uuidString, to: 1, in: stmt)

            var rows: [TaskLogEntry] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                let ts = sqlite3_column_double(stmt, 0)
                guard let msgC = sqlite3_column_text(stmt, 1) else { continue }
                rows.append(TaskLogEntry(timestamp: Date(timeIntervalSince1970: ts), message: String(cString: msgC)))
            }
            return rows
        }
    }

    public func task(id: UUID) throws -> ArchiveTaskRecord? {
        try queue.sync {
            let sql = "SELECT id, operation, request_json, state, progress, error_code, error_message, error_exit_code, command_summary, created_at, updated_at FROM tasks WHERE id = ? LIMIT 1;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                throw ArchiveError(code: .engineFailure, message: "任务查询失败：prepare 失败。")
            }
            defer { sqlite3_finalize(stmt) }

            bindText(id.uuidString, to: 1, in: stmt)
            if sqlite3_step(stmt) == SQLITE_ROW {
                return try decodeTask(from: stmt)
            }
            return nil
        }
    }

    private func execute(sql: String) throws {
        try queue.sync {
            var errorMessage: UnsafeMutablePointer<Int8>?
            if sqlite3_exec(db, sql, nil, nil, &errorMessage) != SQLITE_OK {
                let message: String
                if let errorMessage {
                    message = String(cString: errorMessage)
                } else {
                    message = "unknown"
                }
                sqlite3_free(errorMessage)
                throw ArchiveError(code: .engineFailure, message: "数据库初始化失败：\(message)")
            }
        }
    }

    private func executeInTransaction(_ body: () throws -> Void) throws {
        try executeSQL("BEGIN IMMEDIATE;")
        do {
            try body()
            try executeSQL("COMMIT;")
        } catch {
            try? executeSQL("ROLLBACK;")
            throw error
        }
    }

    private func deleteLogs(taskID: UUID) throws {
        let sql = "DELETE FROM task_logs WHERE task_id = ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw ArchiveError(code: .engineFailure, message: "任务删除失败：日志删除 prepare 失败。")
        }
        defer { sqlite3_finalize(stmt) }
        bindText(taskID.uuidString, to: 1, in: stmt)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw ArchiveError(code: .engineFailure, message: "任务删除失败：日志删除执行失败。")
        }
    }

    private func deleteTaskRow(taskID: UUID) throws {
        let sql = "DELETE FROM tasks WHERE id = ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw ArchiveError(code: .engineFailure, message: "任务删除失败：任务删除 prepare 失败。")
        }
        defer { sqlite3_finalize(stmt) }
        bindText(taskID.uuidString, to: 1, in: stmt)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw ArchiveError(code: .engineFailure, message: "任务删除失败：任务删除执行失败。")
        }
    }

    private func executeSQL(_ sql: String) throws {
        var errorMessage: UnsafeMutablePointer<Int8>?
        if sqlite3_exec(db, sql, nil, nil, &errorMessage) != SQLITE_OK {
            let message: String
            if let errorMessage {
                message = String(cString: errorMessage)
            } else {
                message = "unknown"
            }
            sqlite3_free(errorMessage)
            throw ArchiveError(code: .engineFailure, message: "数据库事务失败：\(message)")
        }
    }

    private func upsert(task: ArchiveTaskRecord) throws {
        let sql = """
        INSERT INTO tasks (
            id, operation, request_json, state, progress,
            error_code, error_message, error_exit_code, command_summary, created_at, updated_at
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
            operation = excluded.operation,
            request_json = excluded.request_json,
            state = excluded.state,
            progress = excluded.progress,
            error_code = excluded.error_code,
            error_message = excluded.error_message,
            error_exit_code = excluded.error_exit_code,
            command_summary = excluded.command_summary,
            updated_at = excluded.updated_at;
        """

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw ArchiveError(code: .engineFailure, message: "任务写入失败：prepare 失败。")
        }
        defer { sqlite3_finalize(stmt) }

        let requestJSON = try String(data: encoder.encode(task.request), encoding: .utf8) ?? "{}"

        bindText(task.id.uuidString, to: 1, in: stmt)
        bindText(task.operation.rawValue, to: 2, in: stmt)
        bindText(requestJSON, to: 3, in: stmt)
        bindText(task.state.rawValue, to: 4, in: stmt)
        sqlite3_bind_double(stmt, 5, task.progress)

        if let error = task.error {
            bindText(error.code.rawValue, to: 6, in: stmt)
            bindText(error.message, to: 7, in: stmt)
            if let exitCode = error.engineExitCode {
                sqlite3_bind_int(stmt, 8, exitCode)
            } else {
                sqlite3_bind_null(stmt, 8)
            }
        } else {
            sqlite3_bind_null(stmt, 6)
            sqlite3_bind_null(stmt, 7)
            sqlite3_bind_null(stmt, 8)
        }

        if let commandSummary = task.commandSummary {
            bindText(commandSummary, to: 9, in: stmt)
        } else {
            sqlite3_bind_null(stmt, 9)
        }

        sqlite3_bind_double(stmt, 10, task.createdAt.timeIntervalSince1970)
        sqlite3_bind_double(stmt, 11, task.updatedAt.timeIntervalSince1970)

        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw ArchiveError(code: .engineFailure, message: "任务写入失败：执行失败。")
        }
    }

    private func bindText(_ value: String, to index: Int32, in stmt: OpaquePointer?) {
        _ = value.withCString { ptr in
            sqlite3_bind_text(stmt, index, ptr, -1, Self.sqliteTransient)
        }
    }

    private func decodeTask(from stmt: OpaquePointer?) throws -> ArchiveTaskRecord? {
        guard let stmt,
              let idC = sqlite3_column_text(stmt, 0),
              let operationC = sqlite3_column_text(stmt, 1),
              let requestC = sqlite3_column_text(stmt, 2),
              let stateC = sqlite3_column_text(stmt, 3) else {
            return nil
        }

        let idString = String(cString: idC)
        let operationString = String(cString: operationC)
        let requestString = String(cString: requestC)
        let stateString = String(cString: stateC)

        guard let id = UUID(uuidString: idString),
              let operation = TaskOperation(rawValue: operationString),
              let state = TaskState(rawValue: stateString),
              let requestData = requestString.data(using: .utf8) else {
            return nil
        }

        let request = try decoder.decode(ArchiveTaskRequest.self, from: requestData)

        var task = ArchiveTaskRecord(id: id, operation: operation, request: request)
        task.state = state
        task.progress = sqlite3_column_double(stmt, 4)
        task.createdAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 9))
        task.updatedAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 10))

        if let cmdC = sqlite3_column_text(stmt, 8) {
            task.commandSummary = String(cString: cmdC)
        }

        if let codeC = sqlite3_column_text(stmt, 5),
           let messageC = sqlite3_column_text(stmt, 6) {
            let codeString = String(cString: codeC)
            if let code = ArchiveErrorCode(rawValue: codeString) {
                let message = String(cString: messageC)
                let exitCode = sqlite3_column_type(stmt, 7) == SQLITE_NULL ? nil : sqlite3_column_int(stmt, 7)
                task.error = ArchiveError(code: code, message: message, engineExitCode: exitCode)
            }
        }

        return task
    }
}
