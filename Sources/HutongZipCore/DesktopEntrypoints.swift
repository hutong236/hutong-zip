import Foundation

public enum MenuBarQuickAction: String, Codable, Sendable {
    case quickCompressZip
    case quickCompress7z
    case quickExtract
    case openMainWindow
}

public enum FinderContextAction: String, Codable, Sendable {
    case compressToZip
    case compressTo7z
    case extractHere
    case extractTo
}

public struct FinderInvocation: Sendable {
    public let action: FinderContextAction
    public let selectedPaths: [String]
    public let destinationPath: String?

    public init(action: FinderContextAction, selectedPaths: [String], destinationPath: String? = nil) {
        self.action = action
        self.selectedPaths = selectedPaths
        self.destinationPath = destinationPath
    }
}

public enum EntrypointRequestFactory {
    public static func requestForMenuAction(
        action: MenuBarQuickAction,
        selectedPaths: [String],
        outputPath: String,
        settings: AppSettings
    ) throws -> ArchiveTaskRequest {
        switch action {
        case .quickCompressZip:
            return ArchiveTaskRequest(
                operation: .compress,
                format: .zip,
                inputPaths: selectedPaths,
                outputPath: outputPath,
                sanitizeForWindows: settings.sanitizeForWindows
            )
        case .quickCompress7z:
            return ArchiveTaskRequest(
                operation: .compress,
                format: .sevenZip,
                inputPaths: selectedPaths,
                outputPath: outputPath,
                sanitizeForWindows: settings.sanitizeForWindows
            )
        case .quickExtract:
            guard selectedPaths.count == 1 else {
                throw ArchiveError(code: .engineFailure, message: "快速解压仅支持单个压缩包输入。")
            }
            return ArchiveTaskRequest(
                operation: .extract,
                inputPaths: selectedPaths,
                outputPath: outputPath,
                conflictPolicy: .skip,
                sanitizeForWindows: settings.sanitizeForWindows
            )
        case .openMainWindow:
            throw ArchiveError(code: .engineFailure, message: "openMainWindow 不生成归档任务请求。")
        }
    }

    public static func requestForFinderInvocation(
        _ invocation: FinderInvocation,
        settings: AppSettings
    ) throws -> ArchiveTaskRequest {
        let destination = invocation.destinationPath ?? FileManager.default.currentDirectoryPath
        switch invocation.action {
        case .compressToZip:
            return ArchiveTaskRequest(
                operation: .compress,
                format: .zip,
                inputPaths: invocation.selectedPaths,
                outputPath: destination,
                sanitizeForWindows: settings.sanitizeForWindows
            )
        case .compressTo7z:
            return ArchiveTaskRequest(
                operation: .compress,
                format: .sevenZip,
                inputPaths: invocation.selectedPaths,
                outputPath: destination,
                sanitizeForWindows: settings.sanitizeForWindows
            )
        case .extractHere:
            guard invocation.selectedPaths.count == 1 else {
                throw ArchiveError(code: .engineFailure, message: "解压动作仅支持单个压缩包输入。")
            }
            return ArchiveTaskRequest(
                operation: .extract,
                inputPaths: invocation.selectedPaths,
                outputPath: destination,
                conflictPolicy: .skip,
                sanitizeForWindows: settings.sanitizeForWindows
            )
        case .extractTo:
            guard invocation.selectedPaths.count == 1 else {
                throw ArchiveError(code: .engineFailure, message: "解压动作仅支持单个压缩包输入。")
            }
            return ArchiveTaskRequest(
                operation: .extract,
                inputPaths: invocation.selectedPaths,
                outputPath: destination,
                conflictPolicy: .skip,
                sanitizeForWindows: settings.sanitizeForWindows
            )
        }
    }
}
