import Foundation

public enum ArchiveFormat: String, Codable, CaseIterable, Sendable {
    case zip
    case sevenZip = "7z"

    public var engineTypeFlag: String {
        switch self {
        case .zip:
            return "-tzip"
        case .sevenZip:
            return "-t7z"
        }
    }
}

public enum TaskOperation: String, Codable, Sendable {
    case compress
    case extract
}

public enum ConflictPolicy: String, Codable, CaseIterable, Sendable {
    case skip
    case overwrite
    case rename

    public var engineFlag: String {
        switch self {
        case .skip:
            return "-aos"
        case .overwrite:
            return "-aoa"
        case .rename:
            return "-aou"
        }
    }
}

public enum ArchiveErrorCode: String, Codable, Sendable {
    case wrongPassword = "E1001"
    case missingVolume = "E1002"
    case corruptedArchive = "E1003"
    case insufficientPermissions = "E1004"
    case outputNotWritable = "E1005"
    case fileInUse = "E1006"
    case insufficientDiskSpace = "E1007"
    case engineFailure = "E1008"
}

public struct ArchiveError: Error, Codable, Sendable {
    public let code: ArchiveErrorCode
    public let message: String
    public let engineExitCode: Int32?

    public init(code: ArchiveErrorCode, message: String, engineExitCode: Int32? = nil) {
        self.code = code
        self.message = message
        self.engineExitCode = engineExitCode
    }
}

public enum TaskState: String, Codable, Sendable {
    case pending
    case running
    case success
    case failed
    case canceled

    public func canTransition(to next: TaskState) -> Bool {
        switch (self, next) {
        case (.pending, .running),
             (.pending, .canceled),
             (.running, .success),
             (.running, .failed),
             (.running, .canceled):
            return true
        default:
            return false
        }
    }
}

public struct ArchiveTaskRequest: Codable, Sendable {
    // Optional for compatibility with records written before 1.4.
    var ownerPID: Int32?
    public let operation: TaskOperation
    public let format: ArchiveFormat?
    public let inputPaths: [String]
    public let outputPath: String
    public let archiveName: String?
    public let splitSizeMB: Int?
    public let password: String?
    public let conflictPolicy: ConflictPolicy?
    public let sanitizeForWindows: Bool

    public init(
        operation: TaskOperation,
        format: ArchiveFormat? = nil,
        inputPaths: [String],
        outputPath: String,
        archiveName: String? = nil,
        splitSizeMB: Int? = nil,
        password: String? = nil,
        conflictPolicy: ConflictPolicy? = nil,
        sanitizeForWindows: Bool = true
    ) {
        self.operation = operation
        self.format = format
        self.inputPaths = inputPaths
        self.outputPath = outputPath
        self.archiveName = archiveName
        self.splitSizeMB = splitSizeMB
        self.password = password
        self.conflictPolicy = conflictPolicy
        self.sanitizeForWindows = sanitizeForWindows
    }

    public var normalizedSplitSizeMB: Int? {
        guard let splitSizeMB else { return nil }
        return splitSizeMB >= 1 ? splitSizeMB : nil
    }
}

public struct TaskLogEntry: Codable, Sendable {
    public let timestamp: Date
    public let message: String

    public init(timestamp: Date = Date(), message: String) {
        self.timestamp = timestamp
        self.message = message
    }
}

public struct ArchiveTaskRecord: Codable, Sendable {
    public let id: UUID
    public let operation: TaskOperation
    public let request: ArchiveTaskRequest
    public var state: TaskState
    public var progress: Double
    public var error: ArchiveError?
    public var commandSummary: String?
    public var createdAt: Date
    public var updatedAt: Date

    public init(id: UUID = UUID(), operation: TaskOperation, request: ArchiveTaskRequest) {
        self.id = id
        self.operation = operation
        self.request = request
        self.state = .pending
        self.progress = 0
        self.error = nil
        self.commandSummary = nil
        self.createdAt = Date()
        self.updatedAt = Date()
    }
}

public struct AppSettings: Codable, Sendable {
    public var defaultFormat: ArchiveFormat
    public var defaultSplitSizeMB: Int?
    public var defaultOutputPath: String
    public var sanitizeForWindows: Bool

    public init(
        defaultFormat: ArchiveFormat = .zip,
        defaultSplitSizeMB: Int? = nil,
        defaultOutputPath: String,
        sanitizeForWindows: Bool = true
    ) {
        self.defaultFormat = defaultFormat
        if let defaultSplitSizeMB, defaultSplitSizeMB >= 1 {
            self.defaultSplitSizeMB = defaultSplitSizeMB
        } else {
            self.defaultSplitSizeMB = nil
        }
        self.defaultOutputPath = defaultOutputPath
        self.sanitizeForWindows = sanitizeForWindows
    }
}
