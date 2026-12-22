import Foundation
import Testing

@testable import HutongZipCore

struct QuickWorkflowTests {
  @Test func sizes() {
    #expect(
      ProcessArchiveService.unpackedSize("2026-01-01 11:21:03 5242886 5242886 2 files, 1 folders")
        == 5_242_886)
    #expect(ProcessArchiveService.unpackedSize("   350 212 1 file") == 350)
    #expect(ProcessArchiveService.unpackedSize("unavailable") == nil)
  }

  @Test func finderPreservesSelection() throws {
    let paths = ["/tmp/资料 1.txt", "/tmp/line\nbreak.txt"]
    let job = FinderJob(.compressToZip, paths: paths)
    let decoded = try JSONDecoder().decode(FinderJob.self, from: JSONEncoder().encode(job))
    let request = try decoded.request(settings: AppSettings(defaultOutputPath: "/"))
    #expect(request.inputPaths == paths)
    #expect(request.outputPath == "/tmp")
    #expect(request.conflictPolicy == .rename)
    #expect(decoded.id == job.id)
  }

  @Test func collisionAndInvalidName() throws {
    let request = ArchiveTaskRequest(
      operation: .compress, format: .zip, inputPaths: ["/tmp/sample.txt"], outputPath: "/tmp")
    let second = try request.prepared(reserved: [request.resultURL.path])
    #expect(second.resultURL.lastPathComponent.hasPrefix("sample ("))
    #expect(throws: ArchiveError.self) { try request.copy(name: "../test").prepared(reserved: []) }
  }

  @Test func pauseAndCancel() throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sleep")
    process.arguments = ["5"]
    try process.run()
    let token = CancellationToken()
    token.attach(process)
    #expect(token.setPaused(true))
    #expect(token.setPaused(false))
    #expect(token.setPaused(true))
    token.cancel()
    process.waitUntilExit()
    #expect(!process.isRunning)
    #expect(process.terminationStatus != 0)
  }

  @Test func realArchiveRoundTrip() async throws {
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: dir) }
    let service = ProcessArchiveService()
    guard service.resolveExecutablePath(fallback: "7zz").hasPrefix("/") else { return }
    let file = dir.appendingPathComponent("测试 空格.txt")
    let bytes = Data("hello".utf8)
    try bytes.write(to: file)
    let store = try SQLiteTaskStore(databasePath: dir.appendingPathComponent("store.sqlite").path)
    let actor = TaskOrchestrator(service: service, taskStore: store)
    let pass = "test-private-483"
    for format in ArchiveFormat.allCases {
      let request = ArchiveTaskRequest(
        operation: .compress, format: format, inputPaths: [file.path],
        outputPath: dir.path, password: pass)
      let id = UUID()
      let first = try await actor.submit(request: request, id: id)
      let next = try await actor.submit(request: request, id: id)
      #expect(first == next)
      for _ in 0..<200 {
        if await actor.ownedIDs().isEmpty { break }
        try await Task.sleep(nanoseconds: 50_000_000)
      }
      let task = try #require(try store.task(id: id))
      #expect(task.state == .success)
      #expect(task.request.password == nil)
      #expect(task.commandSummary?.contains(pass) == false)
      let path = request.resultURL.path
      let listing = try service.inspect(path, password: pass, verify: false)
      #expect(listing.contains(file.lastPathComponent))
      #expect(ProcessArchiveService.unpackedSize(listing) == 5)
      #expect(try service.inspect(path, password: pass, verify: true).contains("通过"))
      #expect(throws: ArchiveError.self) {
        try service.inspect(path, password: "wrong", verify: true)
      }
      let extract = ArchiveTaskRequest(
        operation: .extract, inputPaths: [path], outputPath: dir.path,
        password: pass, conflictPolicy: .rename)
      try service.execute(request: extract, progress: { _ in }, token: nil)
      #expect(try Data(contentsOf: file) == bytes)
      #expect(fm.fileExists(atPath: dir.appendingPathComponent("测试 空格 (2).txt").path))
    }
    #expect(try store.recentTasks(limit: 10).count == 2)
  }
}

extension QuickWorkflowTests {
  @Test func installRepairUpgradeRemove() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    func manage(_ action: String, _ helper: String = "/bin/echo") throws -> String {
      try FinderQuickActionInstaller.manage(action, root: root, helper: helper)
    }
    #expect(try manage("check") == "未安装")
    #expect(try manage("install").hasPrefix("已安装 3/3"))
    #expect(try manage("install").hasPrefix("已安装 3/3"))
    let files = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
    #expect(files.count == 3)
    try fm.removeItem(at: files[0])
    #expect(try manage("check").contains("部分缺失"))
    #expect(try manage("install").contains("3/3"))
    #expect(try manage("check", "/bin/ls").contains("修复"))
    #expect(try manage("install", "/bin/ls").contains("3/3"))
    let other = root.appendingPathComponent("user.workflow")
    try Data("preserve".utf8).write(to: other)
    #expect(try manage("remove") == "未安装")
    #expect(try String(contentsOf: other, encoding: .utf8) == "preserve")
  }
}

extension QuickWorkflowTests {
  @Test func cancellationRemovesOnlyPrivateStaging() async throws {
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: dir) }
    let store = try SQLiteTaskStore(databasePath: dir.appendingPathComponent("db").path)
    let path = dir.appendingPathComponent("engine").path
    try "#!/bin/sh\nexec /bin/sleep 10\n".write(toFile: path, atomically: true, encoding: .utf8)
    try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path)
    let actor = TaskOrchestrator(
      service: ProcessArchiveService(executableResolver: { path }), taskStore: store)
    let request = ArchiveTaskRequest(
      operation: .compress, format: .zip, inputPaths: [path], outputPath: dir.path)
    let id = try await actor.submit(request: request)
    let other = dir.appendingPathComponent("other.txt")
    for _ in 0..<100 {
      if try fm.contentsOfDirectory(atPath: dir.path).contains(where: { $0.hasPrefix(".hutong-") })
      {
        break
      }
      try await Task.sleep(nanoseconds: 20_000_000)
    }
    try Data("keep".utf8).write(to: other)
    try await actor.cancel(taskID: id)
    #expect(try store.task(id: id)?.state == .canceled)
    #expect(try fm.contentsOfDirectory(atPath: dir.path).allSatisfy { !$0.hasPrefix(".hutong-") })
    #expect(try Data(contentsOf: other) == Data("keep".utf8))
  }
}
