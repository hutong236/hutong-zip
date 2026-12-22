import Foundation

public struct FinderJob: Codable, Sendable {
  public let id: UUID
  public let invocation: FinderXPCSubmission
  public let created: Date
  public init(_ action: FinderContextAction, paths: [String]) {
    id = UUID()
    created = Date()
    invocation = FinderXPCSubmission(
      action: action, selectedPaths: paths,
      destinationPath: URL(fileURLWithPath: paths[0]).deletingLastPathComponent().path)
  }
  public static func inbox() throws -> URL {
    let url = try AppGroupPaths.ensureBaseDirectory().appendingPathComponent("FinderInbox")
    try FileManager.default.createDirectory(
      at: url, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    return url
  }
  public func enqueue() throws -> URL {
    let url = try Self.inbox().appendingPathComponent(id.uuidString + ".json")
    try JSONEncoder().encode(self).write(to: url, options: .atomic)
    return url
  }
  public func request(settings: AppSettings) throws -> ArchiveTaskRequest {
    guard created.timeIntervalSinceNow > -60, let first = invocation.selectedPaths.first,
      invocation.selectedPaths.allSatisfy({ $0.hasPrefix("/") })
    else {
      throw ArchiveError(code: .engineFailure, message: "快速操作已过期或输入无效。")
    }
    let directory = URL(fileURLWithPath: first).deletingLastPathComponent().path
    let request = try EntrypointRequestFactory.requestForFinderInvocation(
      FinderInvocation(
        action: invocation.action, selectedPaths: invocation.selectedPaths,
        destinationPath: directory), settings: settings)
    return request.copy(policy: .rename)
  }
}

extension ArchiveTaskRequest {
  public func copy(
    inputs: [String]? = nil, directory: String? = nil, name: String? = nil,
    policy: ConflictPolicy? = nil, secret: String? = nil, redact: Bool = false
  ) -> Self {
    Self(
      operation: operation, format: format, inputPaths: inputs ?? inputPaths,
      outputPath: directory ?? outputPath, archiveName: name ?? archiveName,
      splitSizeMB: splitSizeMB, password: redact ? nil : (secret ?? password),
      conflictPolicy: policy ?? conflictPolicy, sanitizeForWindows: sanitizeForWindows)
  }
  public var baseName: String {
    if let name = archiveName, !name.isEmpty { return name }
    guard inputPaths.count == 1, let first = inputPaths.first else { return "归档" }
    return URL(fileURLWithPath: first).deletingPathExtension().lastPathComponent
  }
  public var resultURL: URL {
    let directory = URL(fileURLWithPath: outputPath)
    guard operation == .compress, let format else { return directory }
    return directory.appendingPathComponent(
      baseName + "." + format.rawValue + (normalizedSplitSizeMB == nil ? "" : ".001"))
  }
  public func prepared(reserved: Set<String>) throws -> Self {
    guard operation == .compress else { return self }
    let stem = baseName
    guard !stem.contains("/"), !stem.contains("\0"), !stem.isEmpty, ![".", ".."].contains(stem)
    else {
      throw ArchiveError(code: .engineFailure, message: "压缩包名称无效。")
    }
    for index in 1...10000 {
      let candidate = copy(name: index == 1 ? stem : "\(stem) (\(index))")
      let path = candidate.resultURL.path
      if !reserved.contains(path), !FileManager.default.fileExists(atPath: path) {
        return candidate
      }
    }
    throw ArchiveError(code: .engineFailure, message: "请更换压缩包名称。")
  }
}

extension ProcessArchiveService {
  public func inspect(
    _ path: String, password: String?, verify: Bool, token: CancellationToken? = nil
  ) throws -> String {
    let process = Process()
    let executable = resolveExecutablePath(fallback: "7zz")
    process.executableURL = URL(
      fileURLWithPath: executable.hasPrefix("/") ? executable : "/usr/bin/env")
    process.arguments =
      (executable.hasPrefix("/") ? [] : [executable]) + [verify ? "t" : "l", "-sccUTF-8", "-bd"]
      + (password.map { ["-p" + $0] } ?? []) + ["--", path]
    let pipe = Pipe()
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = pipe
    process.standardError = pipe
    try process.run()
    token?.register { if process.isRunning { process.terminate() } }
    var data = Data()
    var tail = Data()
    while true {
      let chunk = pipe.fileHandleForReading.availableData
      if chunk.isEmpty { break }
      if data.count < 512000 { data.append(chunk) }
      tail.append(chunk)
      if tail.count > 8192 { tail = tail.suffix(4096) }
    }
    process.waitUntilExit()
    let end = String(decoding: tail, as: UTF8.self)
    let text =
      String(decoding: data, as: UTF8.self)
      + (data.count >= 512000 ? "\n… 仅预览前 512 KB …\n" + end : "")
    if process.terminationStatus != 0 {
      throw ArchiveErrorMapper.map(
        exitCode: process.terminationStatus, stderr: text + end,
        request: ArchiveTaskRequest(operation: .extract, inputPaths: [path], outputPath: ""))
    }
    return verify ? "完整性检测通过\n" + end : text
  }
  public static func unpackedSize(_ listing: String) -> Int64? {
    for line in listing.split(separator: "\n").reversed() {
      let parts = line.split(whereSeparator: { $0.isWhitespace })
      if let i = parts.firstIndex(where: { $0.hasPrefix("file") }), i >= 3,
        let bytes = Int64(parts[i - 3]), Int64(parts[i - 2]) != nil, Int(parts[i - 1]) != nil
      {
        return bytes
      }
    }
    return nil
  }
}
