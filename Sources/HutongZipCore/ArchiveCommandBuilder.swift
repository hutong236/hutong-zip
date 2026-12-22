import Foundation

public struct ArchiveCommand {
    public let executable: String
    public let arguments: [String]

    public init(executable: String = "7zz", arguments: [String]) {
        self.executable = executable
        self.arguments = arguments
    }

    public var summary: String {
        ([executable] + arguments.map { $0.hasPrefix("-p") ? "-p***" : $0 }).joined(separator: " ")
    }
}

public enum ArchiveCommandBuilder {
    public static func build(for request: ArchiveTaskRequest) throws -> ArchiveCommand {
        switch request.operation {
        case .compress:
            return try buildCompressCommand(for: request)
        case .extract:
            return try buildExtractCommand(for: request)
        }
    }

    private static func buildCompressCommand(for request: ArchiveTaskRequest) throws -> ArchiveCommand {
        guard let format = request.format else {
            throw ArchiveError(code: .engineFailure, message: "Compress request requires archive format.")
        }
        guard !request.inputPaths.isEmpty else {
            throw ArchiveError(code: .engineFailure, message: "Compress request requires at least one input path.")
        }

        var args: [String] = ["a", "-bsp1", "-y", format.engineTypeFlag]

        if let splitSizeMB = request.splitSizeMB, splitSizeMB < 1 {
            throw ArchiveError(code: .engineFailure, message: "自定义分卷大小最小为 1MB。")
        }

        if let split = request.normalizedSplitSizeMB {
            args.append("-v\(split)m")
        }

        if let password = request.password, !password.isEmpty {
            args.append("-p\(password)")
            if format == .sevenZip {
                args.append("-mhe=on")
            }
        }

        if request.sanitizeForWindows {
            args.append(contentsOf: ["-xr!__MACOSX", "-xr!.DS_Store", "-xr!._*"])
        }

        let archiveName = request.archiveName ?? defaultArchiveName(for: request.inputPaths)
        let outputPath = NSString(string: request.outputPath).appendingPathComponent("\(archiveName).\(format.rawValue)")

        args.append(outputPath)
        args.append(contentsOf: request.inputPaths)

        return ArchiveCommand(arguments: args)
    }

    private static func buildExtractCommand(for request: ArchiveTaskRequest) throws -> ArchiveCommand {
        guard request.inputPaths.count == 1 else {
            throw ArchiveError(code: .engineFailure, message: "Extract request requires exactly one archive input path.")
        }

        let inputArchive = request.inputPaths[0]
        var args: [String] = ["x", "-bsp1", "-y", inputArchive, "-o\(request.outputPath)"]
        args.append(request.conflictPolicy?.engineFlag ?? ConflictPolicy.skip.engineFlag)

        if let password = request.password, !password.isEmpty {
            args.append("-p\(password)")
        }

        return ArchiveCommand(arguments: args)
    }

    private static func defaultArchiveName(for inputPaths: [String]) -> String {
        if inputPaths.count == 1 {
            return URL(fileURLWithPath: inputPaths[0]).deletingPathExtension().lastPathComponent
        }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return "archive-\(formatter.string(from: Date()))"
    }
}

public enum ArchiveErrorMapper {
    public static func map(exitCode: Int32, stderr: String, request: ArchiveTaskRequest) -> ArchiveError {
        let lower = stderr.lowercased()

        if lower.contains("enter password") || lower.contains("wrong password") || lower.contains("can not open encrypted archive") {
            return ArchiveError(code: .wrongPassword, message: "密码错误。", engineExitCode: exitCode)
        }
        if lower.contains("not enough space") || lower.contains("no space left") {
            return ArchiveError(code: .insufficientDiskSpace, message: "磁盘空间不足。", engineExitCode: exitCode)
        }
        if lower.contains("permission denied") {
            if request.operation == .extract {
                return ArchiveError(code: .outputNotWritable, message: "输出目录不可写。", engineExitCode: exitCode)
            }
            return ArchiveError(code: .insufficientPermissions, message: "文件系统权限不足。", engineExitCode: exitCode)
        }
        if lower.contains("no such file or directory") && lower.contains(".z") {
            return ArchiveError(code: .missingVolume, message: "分卷缺失。", engineExitCode: exitCode)
        }
        if lower.contains("can not open file as archive") || lower.contains("headers error") || lower.contains("is not archive") {
            return ArchiveError(code: .corruptedArchive, message: "压缩包损坏或格式不支持。", engineExitCode: exitCode)
        }
        if lower.contains("file is locked") || lower.contains("being used by another process") {
            return ArchiveError(code: .fileInUse, message: "文件被占用。", engineExitCode: exitCode)
        }
        if (lower.contains("7zz") || lower.contains("7z")) &&
            (lower.contains("no such file or directory") || lower.contains("not found") || lower.contains("can't exec")) {
            return ArchiveError(code: .engineFailure, message: "未找到压缩引擎 7z/7zz，请先安装并确保可执行。", engineExitCode: exitCode)
        }

        return ArchiveError(code: .engineFailure, message: "压缩引擎执行失败。", engineExitCode: exitCode)
    }
}
