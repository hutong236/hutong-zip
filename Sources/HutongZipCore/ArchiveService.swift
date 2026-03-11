import Foundation

public final class CancellationToken: @unchecked Sendable {
    private let lock = NSLock()
    private var onCancelHandlers: [() -> Void] = []
    public private(set) var isCancelled = false

    public init() {}

    public func register(_ handler: @escaping () -> Void) {
        lock.lock()
        defer { lock.unlock() }
        if isCancelled {
            handler()
            return
        }
        onCancelHandlers.append(handler)
    }

    public func cancel() {
        let handlers: [() -> Void]
        lock.lock()
        if isCancelled {
            lock.unlock()
            return
        }
        isCancelled = true
        handlers = onCancelHandlers
        onCancelHandlers.removeAll()
        lock.unlock()

        handlers.forEach { $0() }
    }
}

public struct ArchiveExecutionResult: Sendable {
    public let commandSummary: String
    public let stderr: String
    public let stdout: String
}

public protocol ArchiveServiceProtocol: Sendable {
    @discardableResult
    func execute(
        request: ArchiveTaskRequest,
        progress: @escaping @Sendable (Double) -> Void,
        token: CancellationToken?
    ) throws -> ArchiveExecutionResult
}

public final class ProcessArchiveService: ArchiveServiceProtocol, @unchecked Sendable {
    private let executableResolver: () -> String
    private static let fallbackExecutableDirectories = [
        "/opt/homebrew/bin",
        "/usr/local/bin",
        "/usr/bin",
        "/bin"
    ]

    public init(executableResolver: @escaping () -> String = {
        ProcessInfo.processInfo.environment["HUTONG_ZIP_ENGINE"] ?? "7zz"
    }) {
        self.executableResolver = executableResolver
    }

    @discardableResult
    public func execute(
        request: ArchiveTaskRequest,
        progress: @escaping @Sendable (Double) -> Void,
        token: CancellationToken?
    ) throws -> ArchiveExecutionResult {
        try validateOutputDirectoryWritable(request.outputPath)

        if request.operation == .extract, let selected = request.inputPaths.first {
            let missing = VolumeInspector.missingVolumes(for: selected)
            if !missing.isEmpty {
                throw ArchiveError(code: .missingVolume, message: "缺失分卷: \(missing.joined(separator: ", "))")
            }
        }

        let command = try ArchiveCommandBuilder.build(for: request)
        let extractionBaseline = request.operation == .extract ? snapshotDirectory(request.outputPath) : nil

        let process = Process()
        let resolved = resolveExecutablePath(fallback: command.executable)
        if resolved.hasPrefix("/") {
            process.executableURL = URL(fileURLWithPath: resolved)
            process.arguments = command.arguments
        } else {
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = [resolved] + command.arguments
        }

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        token?.register {
            if process.isRunning {
                process.terminate()
            }
        }

        let progressQueue = DispatchQueue(label: "zip.progress.parser")
        stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else {
                return
            }
            progressQueue.async {
                for line in text.split(whereSeparator: \.isNewline) {
                    if let value = Self.parseProgress(String(line)) {
                        progress(value)
                    }
                }
            }
        }

        do {
            try process.run()
        } catch {
            throw ArchiveError(
                code: .engineFailure,
                message: "无法启动压缩引擎 \(resolved)，请确认已安装或路径配置正确。"
            )
        }

        process.waitUntilExit()
        stdoutPipe.fileHandleForReading.readabilityHandler = nil

        let stdoutData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        let stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        let stdout = String(data: stdoutData, encoding: .utf8) ?? ""
        let stderr = String(data: stderrData, encoding: .utf8) ?? ""

        if token?.isCancelled == true {
            if request.operation == .extract, let baseline = extractionBaseline {
                cleanupExtractArtifacts(outputPath: request.outputPath, baseline: baseline)
            }
            throw ArchiveError(code: .engineFailure, message: "任务已取消。", engineExitCode: process.terminationStatus)
        }

        guard process.terminationStatus == 0 else {
            if request.operation == .extract, let baseline = extractionBaseline {
                cleanupExtractArtifacts(outputPath: request.outputPath, baseline: baseline)
            }
            throw ArchiveErrorMapper.map(exitCode: process.terminationStatus, stderr: stderr, request: request)
        }

        progress(1.0)
        return ArchiveExecutionResult(commandSummary: command.summary, stderr: stderr, stdout: stdout)
    }

    private func resolveExecutablePath(fallback: String) -> String {
        Self.resolveExecutablePath(
            preferred: executableResolver(),
            fallback: fallback,
            envPath: ProcessInfo.processInfo.environment["PATH"],
            appBundleExecutableDirectory: Bundle.main.executableURL?.deletingLastPathComponent().path
        )
    }

    static func resolveExecutablePath(
        preferred: String,
        fallback: String,
        envPath: String?,
        appBundleExecutableDirectory: String?,
        fileIsExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
    ) -> String {
        let candidates = candidateExecutableNames(preferred: preferred, fallback: fallback)

        for absolutePath in candidates where absolutePath.hasPrefix("/") {
            if fileIsExecutable(absolutePath) {
                return absolutePath
            }
        }

        let commandNames = candidates.filter { !$0.hasPrefix("/") }
        if commandNames.isEmpty {
            return fallback
        }

        if let appBundleExecutableDirectory, !appBundleExecutableDirectory.isEmpty {
            for name in commandNames {
                let candidate = URL(fileURLWithPath: appBundleExecutableDirectory, isDirectory: true)
                    .appendingPathComponent(name)
                    .path
                if fileIsExecutable(candidate) {
                    return candidate
                }
            }
        }

        if let envPath, !envPath.isEmpty {
            for segment in envPath.split(separator: ":") {
                for name in commandNames {
                    let candidate = URL(fileURLWithPath: String(segment), isDirectory: true)
                        .appendingPathComponent(name)
                        .path
                    if fileIsExecutable(candidate) {
                        return candidate
                    }
                }
            }
        }

        for directory in fallbackExecutableDirectories {
            for name in commandNames {
                let candidate = URL(fileURLWithPath: directory, isDirectory: true)
                    .appendingPathComponent(name)
                    .path
                if fileIsExecutable(candidate) {
                    return candidate
                }
            }
        }

        return fallback
    }

    private static func candidateExecutableNames(preferred: String, fallback: String) -> [String] {
        var values: [String] = []
        func appendUnique(_ value: String) {
            guard !value.isEmpty, !values.contains(value) else { return }
            values.append(value)
        }

        appendUnique(preferred)
        appendUnique(fallback)
        appendUnique("7zz")
        appendUnique("7z")
        return values
    }

    private func snapshotDirectory(_ path: String) -> Set<String> {
        let url = URL(fileURLWithPath: path, isDirectory: true)
        let items = (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []
        return Set(items)
    }

    private func cleanupExtractArtifacts(outputPath: String, baseline: Set<String>) {
        let manager = FileManager.default
        let currentItems = (try? manager.contentsOfDirectory(atPath: outputPath)) ?? []
        for item in currentItems where !baseline.contains(item) {
            let path = NSString(string: outputPath).appendingPathComponent(item)
            try? manager.removeItem(atPath: path)
        }
    }

    private func validateOutputDirectoryWritable(_ path: String) throws {
        let manager = FileManager.default
        var isDirectory: ObjCBool = false
        guard manager.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw ArchiveError(code: .outputNotWritable, message: "输出目录不存在或不可访问。")
        }

        let probeURL = URL(fileURLWithPath: path, isDirectory: true)
            .appendingPathComponent(".hutong-zip-write-probe-\(UUID().uuidString)")
        do {
            try Data("probe".utf8).write(to: probeURL, options: .atomic)
            try manager.removeItem(at: probeURL)
        } catch {
            throw ArchiveError(code: .outputNotWritable, message: "输出目录不可写。")
        }
    }

    private static func parseProgress(_ line: String) -> Double? {
        let pattern = "([0-9]{1,3})%"
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return nil
        }
        let range = NSRange(line.startIndex..<line.endIndex, in: line)
        guard let match = regex.firstMatch(in: line, range: range),
              let valueRange = Range(match.range(at: 1), in: line),
              let value = Double(line[valueRange]) else {
            return nil
        }
        return min(max(value / 100.0, 0), 1)
    }
}
