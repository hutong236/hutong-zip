import AppKit
import Combine
import Foundation
import HutongZipCore
import SwiftUI
import UniformTypeIdentifiers

@main
struct HutongZipDesktopApp: App {
  @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
  var body: some Scene {
    Settings { SettingsPanelView().environmentObject(delegate.model) }
      .commands {
        CommandGroup(after: .newItem) {
          Button("打开主窗口") { delegate.showMain() }.keyboardShortcut("n")
        }
      }
  }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
  let model = DesktopAppModel.bootstrap()
  private var menu: MenuBarController?
  private var hud: ProgressHUDController?
  private var main: NSWindow?
  private var preferences: NSWindow?
  func applicationDidFinishLaunching(_ notification: Notification) {
    model.showMain = { [weak self] in self?.showMain() }
    model.showSettings = { [weak self] in self?.showSettings() }
    menu = MenuBarController(model: model)
    hud = ProgressHUDController(model: model)
    applyAppIcon()
    if !CommandLine.arguments.contains("--finder") { showMain() }
  }
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    guard !model.owned.isEmpty else { return .terminateNow }
    let alert = NSAlert()
    alert.messageText = "仍有归档任务正在执行"
    alert.informativeText = "退出前需停止任务并清理临时文件。"
    alert.addButton(withTitle: "继续运行")
    alert.addButton(withTitle: "取消任务并退出")
    guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
    Task {
      await model.stopAll()
      sender.reply(toApplicationShouldTerminate: true)
    }
    return .terminateLater
  }
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool
  {
    showMain()
    return false
  }
  func showMain() {
    if main == nil {
      let window = NSWindow(
        contentViewController: NSHostingController(
          rootView: MainWindowView().environmentObject(model)))
      window.title = "Hutong Zip"
      window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
      window.isReleasedWhenClosed = false
      window.isRestorable = false
      window.setContentSize(NSSize(width: 780, height: 690))
      window.center()
      main = window
    }
    NSApp.activate(ignoringOtherApps: true)
    main?.makeKeyAndOrderFront(nil)
  }
  func showSettings() {
    if preferences == nil {
      let window = NSWindow(
        contentViewController: NSHostingController(
          rootView: SettingsPanelView().environmentObject(model)))
      window.title = "Hutong Zip 设置"
      window.isReleasedWhenClosed = false
      window.center()
      preferences = window
    }
    NSApp.activate(ignoringOtherApps: true)
    preferences?.makeKeyAndOrderFront(nil)
  }
  func applyAppIcon() {
    guard let iconURL = Bundle.main.url(forResource: "AppIcon", withExtension: "png"),
      let iconImage = NSImage(contentsOf: iconURL)
    else {
      return
    }
    NSApp.applicationIconImage = iconImage
  }
}

@MainActor
final class DesktopAppModel: ObservableObject {
  var showMain: () -> Void = {}
  var showSettings: () -> Void = {}
  @Published var separate = false
  @Published var folder = false
  @Published var estimates: [UUID: String] = [:]
  private var started: [UUID: Date] = [:]
  private var inputBytes: [UUID: Int64] = [:]
  @Published var paused = Set<UUID>()
  func togglePause(_ id: UUID) {
    let pause = !paused.contains(id)
    Task {
      if await orchestrator.setPaused(pause, id: id) {
        if pause { paused.insert(id) } else { paused.remove(id) }
        started[id] = nil
      }
    }
  }
  @Published var owned = Set<UUID>()
  @Published var report: String?
  @Published var inspecting = false
  @Published var operation: TaskOperation = .compress
  @Published var selectedInputs: [String] = []
  @Published var format: ArchiveFormat = .zip
  @Published var archiveName = ""
  @Published var splitSizeText = ""
  @Published var password = ""
  @Published var conflictPolicy: ConflictPolicy = .rename
  @Published var outputPath = ""
  @Published var sanitizeForWindows = true

  @Published var tasks: [ArchiveTaskRecord] = []
  @Published var selectedTaskLogs: [TaskLogEntry] = []
  @Published var currentLogTaskID: UUID?
  @Published var errorMessage: String?
  @Published var quickActionInstallMessage: String?

  @Published var settings: AppSettings

  private let orchestrator: TaskOrchestrator
  private let settingsStore: FileSettingsStore
  private let xpcServer: FinderXPCServer
  private var pollingTask: Task<Void, Never>?
  private var lastPrune = Date.distantPast
  func clearCompleted(before: Date = Date()) {
    Task {
      do {
        let records = try await orchestrator.recentTasks(limit: 100000)
        for task in records where task.state == .success && task.updatedAt < before {
          try await orchestrator.removeTask(taskID: task.id)
        }
        try await refreshTasksOnce()
      } catch { present(error) }
    }
  }

  private init(
    settings: AppSettings,
    orchestrator: TaskOrchestrator,
    settingsStore: FileSettingsStore,
    xpcServer: FinderXPCServer
  ) {
    self.settings = settings
    self.orchestrator = orchestrator
    self.settingsStore = settingsStore
    self.xpcServer = xpcServer

    self.format = settings.defaultFormat
    self.splitSizeText = settings.defaultSplitSizeMB.map(String.init) ?? ""
    self.outputPath = settings.defaultOutputPath
    self.sanitizeForWindows = settings.sanitizeForWindows

    Task {
      _ = try? await orchestrator.recoverOrphanedTasks(updatedBefore: Date().addingTimeInterval(-5))
    }
    startPolling()
  }

  static func bootstrap() -> DesktopAppModel {
    do {
      let settingsURL = try AppGroupPaths.settingsURL()
      let settingsStore = FileSettingsStore(fileURL: settingsURL)
      let settings = try settingsStore.load()

      let taskStore = try SQLiteTaskStore(databasePath: AppGroupPaths.databaseURL().path)
      let orchestrator = TaskOrchestrator(service: ProcessArchiveService(), taskStore: taskStore)
      let bridge = FinderTaskXPCBridge(orchestrator: orchestrator, settingsStore: settingsStore)
      let xpcServer = FinderXPCServer(bridge: bridge)
      try xpcServer.start()

      return DesktopAppModel(
        settings: settings,
        orchestrator: orchestrator,
        settingsStore: settingsStore,
        xpcServer: xpcServer
      )
    } catch {
      fatalError("Failed bootstrapping desktop app: \(error)")
    }
  }

  func addInputItems() {
    let panel = NSOpenPanel()
    panel.canChooseFiles = true
    panel.canChooseDirectories = true
    panel.allowsMultipleSelection = true
    panel.canCreateDirectories = false
    if panel.runModal() == .OK {
      mergeInputs(panel.urls.map(\.path))
    }
  }

  func chooseSingleArchive() {
    let panel = NSOpenPanel()
    panel.canChooseFiles = true
    panel.canChooseDirectories = false
    panel.allowsMultipleSelection = true
    if panel.runModal() == .OK {
      clearInputs()
      mergeInputs(panel.urls.map(\.path))
      operation = .extract
    }
  }

  func chooseOutputDirectory() {
    let panel = NSOpenPanel()
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.canCreateDirectories = true
    panel.allowsMultipleSelection = false
    if panel.runModal() == .OK, let url = panel.url {
      outputPath = url.path
    }
  }

  func clearInputs() {
    selectedInputs = []
    password = ""
    archiveName = ""
  }

  func submitCurrentTask() {
    do {
      let initial = try makeRequestFromForm()
      let groups =
        operation == .extract || separate ? selectedInputs.map { [$0] } : [selectedInputs]
      let useFolder = operation == .extract && folder
      let source = UserDefaults.standard.object(forKey: "useSource") as? Bool ?? true
      let perSource =
        source
        && outputPath == URL(fileURLWithPath: selectedInputs[0]).deletingLastPathComponent().path
      Task {
        for inputs in groups {
          do {
            let input = URL(fileURLWithPath: inputs[0])
            var destination =
              perSource
              ? input.deletingLastPathComponent() : URL(fileURLWithPath: initial.outputPath)
            if useFolder {
              let stem = input.deletingPathExtension().lastPathComponent
              guard !["", ".", ".."].contains(stem) else {
                throw CocoaError(.fileWriteInvalidFileName)
              }
              let parent = destination
              destination = parent.appendingPathComponent(stem)
              var index = 2
              while FileManager.default.fileExists(atPath: destination.path) {
                destination = parent.appendingPathComponent(stem + " (\(index))")
                index += 1
              }
              try FileManager.default.createDirectory(
                at: destination, withIntermediateDirectories: false)
            }
            try await orchestrator.submit(
              request: initial.copy(inputs: inputs, directory: destination.path))
          } catch { present(error) }
        }
        try? await refreshTasksOnce()
      }
      password = ""
    } catch { present(error) }
  }

  func inspect(verify: Bool) {
    guard let path = selectedInputs.first else { return }
    let secret = password.isEmpty ? nil : password
    inspecting = true
    Task {
      defer { inspecting = false }
      do {
        report = try await Task.detached {
          try ProcessArchiveService().inspect(path, password: secret, verify: verify)
        }.value
      } catch { present(error) }
    }
  }

  func retryWithPassword(_ task: ArchiveTaskRecord) {
    let alert = NSAlert()
    alert.messageText = "输入密码 · " + task.title
    let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
    alert.accessoryView = field
    alert.window.initialFirstResponder = field
    alert.addButton(withTitle: "重试")
    alert.addButton(withTitle: "取消")
    guard alert.runModal() == .alertFirstButtonReturn, !field.stringValue.isEmpty else { return }
    let request = task.request.copy(secret: field.stringValue)
    Task {
      do { try await orchestrator.submit(request: request) } catch { present(error) }
    }
  }

  func stopAll() async {
    for id in await orchestrator.ownedIDs() { try? await orchestrator.cancel(taskID: id) }
  }

  func cancel(taskID: UUID) {
    Task {
      do {
        try await orchestrator.cancel(taskID: taskID)
        try await refreshTasksOnce()
      } catch {
        present(error)
      }
    }
  }

  func retry(taskID: UUID) {
    Task {
      do {
        _ = try await orchestrator.retry(taskID: taskID)
        try await refreshTasksOnce()
      } catch {
        present(error)
      }
    }
  }

  func clearTask(taskID: UUID) {
    Task {
      do {
        try await orchestrator.removeTask(taskID: taskID)
        if currentLogTaskID == taskID {
          currentLogTaskID = nil
          selectedTaskLogs = []
        }
        try await refreshTasksOnce()
      } catch {
        present(error)
      }
    }
  }

  func loadLogs(taskID: UUID) {
    Task {
      do {
        let logs = try await orchestrator.taskLogs(taskID: taskID)
        selectedTaskLogs = logs
        currentLogTaskID = taskID
      } catch {
        present(error)
      }
    }
  }

  func clearCurrentTaskLogs() {
    guard let taskID = currentLogTaskID else { return }
    Task {
      do {
        try await orchestrator.clearTaskLogs(taskID: taskID)
        selectedTaskLogs = []
      } catch {
        present(error)
      }
    }
  }

  func updateSettings(format: ArchiveFormat, splitSize: Int?, outputPath: String, sanitize: Bool) {
    var updated = settings
    updated.defaultFormat = format
    if let splitSize, splitSize >= 1 {
      updated.defaultSplitSizeMB = splitSize
    } else {
      updated.defaultSplitSizeMB = nil
    }
    updated.defaultOutputPath = outputPath
    updated.sanitizeForWindows = sanitize

    do {
      try settingsStore.save(updated)
      settings = updated

      self.format = updated.defaultFormat
      self.splitSizeText = settings.defaultSplitSizeMB.map(String.init) ?? ""
      if let path = selectedInputs.first,
        UserDefaults.standard.object(forKey: "useSource") as? Bool ?? true
      {
        self.outputPath = URL(fileURLWithPath: path).deletingLastPathComponent().path
      } else {
        self.outputPath = updated.defaultOutputPath
      }
      self.sanitizeForWindows = updated.sanitizeForWindows
    } catch {
      present(error)
    }
  }

  func manageServices(_ action: String = "check") {
    do {
      quickActionInstallMessage = try FinderQuickActionInstaller.manage(action)
    } catch {
      quickActionInstallMessage = (error as? ArchiveError)?.message ?? error.localizedDescription
    }
  }

  func runQuickMenuAction(_ action: MenuBarQuickAction) {
    Task {
      do {
        let selection = try quickActionSelection(action)
        guard !selection.paths.isEmpty else {
          return
        }

        let request = try EntrypointRequestFactory.requestForMenuAction(
          action: action,
          selectedPaths: selection.paths,
          outputPath: selection.outputPath,
          settings: settings
        )
        _ = try await orchestrator.submit(request: request.copy(policy: .rename))
        try await refreshTasksOnce()
      } catch {
        present(error)
      }
    }
  }

  func handleDrop(providers: [NSItemProvider]) -> Bool {
    var accepted = false
    for provider in providers
    where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
      accepted = true
      provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
        guard let item else { return }
        let path: String?
        if let data = item as? Data,
          let url = URL(dataRepresentation: data, relativeTo: nil)
        {
          path = url.path
        } else if let url = item as? URL {
          path = url.path
        } else if let str = item as? String,
          let url = URL(string: str)
        {
          path = url.path
        } else {
          path = nil
        }

        if let path {
          Task { @MainActor in
            self.mergeInputs([path])
          }
        }
      }
    }
    return accepted
  }

  func openMainWindow() { showMain() }

  private func makeRequestFromForm() throws -> ArchiveTaskRequest {
    guard !selectedInputs.isEmpty else {
      throw ArchiveError(code: .engineFailure, message: "请先选择输入文件。")
    }

    if outputPath.isEmpty {
      throw ArchiveError(code: .engineFailure, message: "请先选择输出目录。")
    }

    switch operation {
    case .compress:
      let splitSize: Int?
      if splitSizeText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        splitSize = nil
      } else if let value = Int(splitSizeText), value >= 1 {
        splitSize = value
      } else {
        throw ArchiveError(code: .engineFailure, message: "分卷大小需为大于等于 1 的整数。")
      }

      return ArchiveTaskRequest(
        operation: .compress,
        format: format,
        inputPaths: selectedInputs,
        outputPath: outputPath,
        archiveName: separate || archiveName.isEmpty ? nil : archiveName,
        splitSizeMB: splitSize,
        password: password.isEmpty ? nil : password,
        conflictPolicy: nil,
        sanitizeForWindows: sanitizeForWindows
      )

    case .extract:
      return ArchiveTaskRequest(
        operation: .extract,
        format: nil,
        inputPaths: selectedInputs,
        outputPath: outputPath,
        archiveName: nil,
        splitSizeMB: nil,
        password: password.isEmpty ? nil : password,
        conflictPolicy: conflictPolicy,
        sanitizeForWindows: sanitizeForWindows
      )
    }
  }

  private func quickActionSelection(_ action: MenuBarQuickAction) throws -> (
    paths: [String], outputPath: String
  ) {
    switch action {
    case .quickCompressZip, .quickCompress7z:
      let panel = NSOpenPanel()
      panel.canChooseFiles = true
      panel.canChooseDirectories = true
      panel.allowsMultipleSelection = true
      panel.canCreateDirectories = false
      guard panel.runModal() == .OK else {
        return ([], settings.defaultOutputPath)
      }
      return (
        panel.urls.map(\.path),
        panel.urls.first?.deletingLastPathComponent().path ?? settings.defaultOutputPath
      )

    case .quickExtract:
      let archivePanel = NSOpenPanel()
      archivePanel.canChooseFiles = true
      archivePanel.canChooseDirectories = false
      archivePanel.allowsMultipleSelection = false
      archivePanel.allowedContentTypes = [.archive]
      guard archivePanel.runModal() == .OK, let archive = archivePanel.url else {
        return ([], settings.defaultOutputPath)
      }

      return ([archive.path], archive.deletingLastPathComponent().path)

    case .openMainWindow:
      openMainWindow()
      return ([], settings.defaultOutputPath)
    }
  }

  private func mergeInputs(_ paths: [String]) {
    let empty = selectedInputs.isEmpty
    for path in paths where !path.isEmpty && !selectedInputs.contains(path) {
      selectedInputs.append(path)
    }
    if empty, let path = selectedInputs.first,
      UserDefaults.standard.object(forKey: "useSource") as? Bool ?? true
    {
      outputPath = URL(fileURLWithPath: path).deletingLastPathComponent().path
    }
    operation =
      selectedInputs.allSatisfy {
        ["zip", "7z", "rar", "tar", "gz", "xz", "bz2", "tgz", "001"].contains(
          URL(fileURLWithPath: $0).pathExtension.lowercased())
          && !URL(fileURLWithPath: $0).hasDirectoryPath
      } ? .extract : .compress
  }

  private func receiveJobs() async throws {
    let inbox = try FinderJob.inbox()
    for url in try FileManager.default.contentsOfDirectory(
      at: inbox, includingPropertiesForKeys: nil) where url.pathExtension == "json"
    {
      do {
        let job = try JSONDecoder().decode(FinderJob.self, from: Data(contentsOf: url))
        guard url.deletingPathExtension().lastPathComponent == job.id.uuidString else { continue }
        try await orchestrator.submit(request: job.request(settings: settings), id: job.id)
        try? FileManager.default.removeItem(at: url)
      } catch {
        try? FileManager.default.removeItem(at: url)
        present(error)
      }
    }
  }

  private func startPolling() {
    pollingTask = Task {
      while !Task.isCancelled {
        do {
          try await receiveJobs()
          let days = UserDefaults.standard.integer(forKey: "historyDays")
          if days > 0 && lastPrune.timeIntervalSinceNow < -3600 {
            lastPrune = Date()
            clearCompleted(before: Date().addingTimeInterval(-Double(days) * 86400))
          }
          try await refreshTasksOnce()
        } catch {
          await MainActor.run {
            self.present(error)
          }
        }
        try? await Task.sleep(nanoseconds: 500_000_000)
      }
    }
  }

  private func refreshTasksOnce() async throws {
    owned = await orchestrator.ownedIDs()
    paused.formIntersection(owned)
    let latest = try await orchestrator.recentTasks(limit: 1000)
    started = started.filter { owned.contains($0.key) }
    inputBytes = inputBytes.filter { owned.contains($0.key) }
    var labels = [UUID: String]()
    for task in latest
    where task.state == .running && owned.contains(task.id) && !paused.contains(task.id) {
      let id = task.id
      if started[id] == nil {
        started[id] = Date()
        let bytes = task.request.inputPaths.compactMap { path -> Int64? in
          let values = try? URL(fileURLWithPath: path).resourceValues(forKeys: [
            .isRegularFileKey, .fileSizeKey,
          ])
          guard values?.isRegularFile == true, let count = values?.fileSize else { return nil }
          return Int64(count)
        }
        if bytes.count == task.request.inputPaths.count { inputBytes[id] = bytes.reduce(0, +) }
      }
      var parts = [task.operation == .compress ? "正在压缩" : "正在解压"]
      if let bytes = inputBytes[id] {
        parts.append("输入 " + ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
      }
      let elapsed = -(started[id]?.timeIntervalSinceNow ?? 0)
      if elapsed > 3 && task.progress > 0.03 && task.progress < 1 {
        let seconds = Int((elapsed * (1 - task.progress) / task.progress).rounded(.up))
        parts.append("约剩 \(seconds) 秒")
      }
      labels[id] = parts.joined(separator: " · ")
    }
    estimates = labels
    tasks = latest.sorted { $0.active == $1.active ? $0.updatedAt > $1.updatedAt : $0.active }
    if let currentLogTaskID {
      selectedTaskLogs = try await orchestrator.taskLogs(taskID: currentLogTaskID)
    }
  }

  private func present(_ error: Error) {
    if let archiveError = error as? ArchiveError {
      errorMessage = "[\(archiveError.code.rawValue)] \(archiveError.message)"
    } else {
      errorMessage = error.localizedDescription
    }
  }
}
