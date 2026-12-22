import Foundation

public final class CancellationToken: @unchecked Sendable {
    private let lock = NSLock()
    private var onCancelHandlers: [() -> Void] = []
    private weak var engine: Process?
    private var suspended = false
    func attach(_ process: Process) {
        lock.withLock {
            engine = process
            if canceled && process.isRunning { process.terminate() }
        }
    }
    func setPaused(_ paused: Bool) -> Bool {
        lock.withLock {
            guard let engine, engine.isRunning, !canceled else { return false }
            if suspended == paused { return true }
            guard paused ? engine.suspend() : engine.resume() else { return false }
            suspended = paused
            return true
        }
    }
    private var canceled = false
    public var isCancelled: Bool { lock.withLock { canceled } }

    public init() {}

    public func register(_ handler: @escaping () -> Void) {
        lock.lock()
        if canceled {
            lock.unlock()
            handler()
            return
        }
        onCancelHandlers.append(handler)
        lock.unlock()
    }

    public func cancel() {
        let handlers: [() -> Void]
        lock.lock()
        if canceled {
            lock.unlock()
            return
        }
        canceled = true
        if let engine, engine.isRunning {
            if suspended { _ = engine.resume() }
            engine.terminate()
        }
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

        if token?.isCancelled == true { throw ArchiveError(code: .engineFailure, message: "已取消") }
        let fm = FileManager.default
        let destination = URL(fileURLWithPath: request.outputPath)
        if request.operation == .extract, let path = request.inputPaths.first,
           let listing = try? inspect(path, password: request.password, verify: false, token: token),
           let bytes = Self.unpackedSize(listing),
           let available = try? fm.attributesOfFileSystem(forPath: destination.path)[.systemFreeSize] as? NSNumber,
           available.int64Value < bytes {
            throw ArchiveError(code: .insufficientDiskSpace, message: "解压需要 " + ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) + "，剩余空间不足。")
        }
        // Only clean up this job's private directory, never unrelated concurrent writes.
        if request.operation == .compress {
            let output = destination.resolvingSymlinksInPath().standardizedFileURL.path + "/"
            for input in request.inputPaths {
                let url = URL(fileURLWithPath: input).resolvingSymlinksInPath().standardizedFileURL
                if url.hasDirectoryPath && output.hasPrefix(url.path + "/") {
                    throw ArchiveError(code: .outputNotWritable, message: "请将压缩包保存到输入文件夹之外。")
                }
            }
        }
        let staged = request.operation == .compress || request.conflictPolicy == .rename
        let staging = destination.appendingPathComponent(".hutong-" + UUID().uuidString)
        if staged { try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]) }
        defer { if staged { try? fm.removeItem(at: staging) } }
        let command = try ArchiveCommandBuilder.build(for: staged ? request.copy(directory: staging.path) : request)
        if token?.isCancelled == true { throw ArchiveError(code: .engineFailure, message: "已取消") }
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
        process.standardInput = FileHandle.nullDevice
        let diagnostics = DiagnosticBuffer()
        process.standardOutput = stdoutPipe
        process.standardError = stdoutPipe

        do {
            try process.run()
            token?.attach(process)
        } catch {
            throw ArchiveError(
                code: .engineFailure,
                message: "无法启动压缩引擎 \(resolved)，请确认已安装或路径配置正确。"
            )
        }

        while true {
            let chunk = stdoutPipe.fileHandleForReading.availableData
            if chunk.isEmpty { break }
            diagnostics.append(chunk)
            let text = String(decoding: chunk, as: UTF8.self)
            for line in text.split(whereSeparator: \.isNewline) {
                if let value = Self.parseProgress(String(line)) { progress(value) }
            }
        }
        process.waitUntilExit()
        let stderrData = diagnostics.contents
        let stdout = String(decoding: stderrData, as: UTF8.self)
        let stderr = stdout

        if token?.isCancelled == true {
            throw ArchiveError(code: .engineFailure, message: "任务已取消。", engineExitCode: process.terminationStatus)
        }

        guard process.terminationStatus == 0 else {
            throw ArchiveErrorMapper.map(exitCode: process.terminationStatus, stderr: stderr, request: request)
        }

        if staged {
            let files = try fm.contentsOfDirectory(at: staging, includingPropertiesForKeys: nil)
            var moved: [(URL, URL)] = []
            do {
                for file in files {
                    if token?.isCancelled == true { throw ArchiveError(code: .engineFailure, message: "已取消") }
                    var target = destination.appendingPathComponent(file.lastPathComponent)
                    var index = 2
                    while request.operation == .extract && fm.fileExists(atPath: target.path) {
                        let suffix = file.pathExtension.isEmpty ? "" : "." + file.pathExtension
                        target = destination.appendingPathComponent(file.deletingPathExtension().lastPathComponent + " (\(index))" + suffix)
                        index += 1
                    }
                    try fm.moveItem(at: file, to: target)
                    moved.append((file, target))
                }
            } catch {
                for (file, target) in moved.reversed() { try? fm.moveItem(at: target, to: file) }
                throw error
            }
        }
        progress(1.0)
        var summary = try ArchiveCommandBuilder.build(for: request).summary
        if request.operation == .compress,
           let match = stderr.firstMatchOfSizes(), match.0 > 0 {
            summary += String(format: "\n压缩后占比 %.1f%%", 100 * match.1 / match.0)
        }
        return ArchiveExecutionResult(commandSummary: summary, stderr: stderr, stdout: stdout)
    }

    func resolveExecutablePath(fallback: String) -> String {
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

private final class DiagnosticBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    var contents: Data { lock.withLock { data } }
    func append(_ chunk: Data) {
        lock.withLock {
            data.append(chunk)
            if data.count > 65536 { data = data.suffix(32768) }
        }
    }
}

private extension String {
    func firstMatchOfSizes() -> (Double, Double)? {
        func size(_ pattern: String) -> Double? {
            guard let match = try? NSRegularExpression(pattern: pattern).firstMatch(in: self, range: NSRange(startIndex..., in: self)),
                  let range = Range(match.range(at: 1), in: self) else { return nil }
            return Double(self[range])
        }
        guard let input = size("([0-9]+) bytes \\("),
              let output = size("Archive size: ([0-9]+)") else { return nil }
        return (input, output)
    }
}
