import AppKit
import Combine
import Foundation
import QuartzCore
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications
import HutongZipCore

@main
struct HutongZipDesktopApp: App {
    @StateObject private var model = DesktopAppModel.bootstrap()
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup("Hutong Zip") {
            MainWindowView()
                .environmentObject(model)
                .onAppear {
                    appDelegate.bind(model: model)
                    appDelegate.applyAppIcon()
                }
        }

        Settings {
            SettingsPanelView()
                .environmentObject(model)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var menuBarController: MenuBarController?
    private var progressHUDController: ProgressHUDController?

    func bind(model: DesktopAppModel) {
        if let menuBarController {
            menuBarController.model = model
        } else {
            menuBarController = MenuBarController(model: model)
        }

        if let progressHUDController {
            progressHUDController.model = model
        } else {
            progressHUDController = ProgressHUDController(model: model)
        }
    }

    func applyAppIcon() {
        guard let iconURL = Bundle.main.url(forResource: "AppIcon", withExtension: "png"),
              let iconImage = NSImage(contentsOf: iconURL) else {
            return
        }
        NSApp.applicationIconImage = iconImage
    }
}

@MainActor
final class DesktopAppModel: ObservableObject {
    @Published var operation: TaskOperation = .compress
    @Published var selectedInputs: [String] = []
    @Published var format: ArchiveFormat = .zip
    @Published var archiveName = ""
    @Published var splitSizeText = ""
    @Published var password = ""
    @Published var conflictPolicy: ConflictPolicy = .skip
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
    private var previousTaskState: [UUID: TaskState] = [:]
    private let staleTaskRecoveryGraceSeconds: TimeInterval = 5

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
        self.splitSizeText = ""
        self.outputPath = settings.defaultOutputPath
        self.sanitizeForWindows = settings.sanitizeForWindows

        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        recoverOrphanedTasksAtStartup()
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
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.archive]
        if panel.runModal() == .OK, let url = panel.url {
            selectedInputs = [url.path]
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
    }

    func submitCurrentTask() {
        Task {
            do {
                let request = try makeRequestFromForm()
                _ = try await orchestrator.submit(request: request)
                try await refreshTasksOnce()
            } catch {
                present(error)
            }
        }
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
            self.splitSizeText = ""
            self.outputPath = updated.defaultOutputPath
            self.sanitizeForWindows = updated.sanitizeForWindows
        } catch {
            present(error)
        }
    }

    func installFinderQuickActions() {
        do {
            let cliPath = try resolveCLIPathForQuickActions()
            let installed = try FinderQuickActionInstaller.install(cliPath: cliPath)
            quickActionInstallMessage = "已安装 \(installed.count) 个快速操作，可在 Finder 右键 -> 快速操作 使用。"
        } catch {
            present(error)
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
                _ = try await orchestrator.submit(request: request)
                try await refreshTasksOnce()
            } catch {
                present(error)
            }
        }
    }

    func handleDrop(providers: [NSItemProvider]) -> Bool {
        var accepted = false
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            accepted = true
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                guard let item else { return }
                let path: String?
                if let data = item as? Data,
                   let url = URL(dataRepresentation: data, relativeTo: nil) {
                    path = url.path
                } else if let url = item as? URL {
                    path = url.path
                } else if let str = item as? String,
                          let url = URL(string: str) {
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

    func openMainWindow() {
        NSApp.activate(ignoringOtherApps: true)
        for window in NSApp.windows {
            window.makeKeyAndOrderFront(nil)
        }
    }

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
                archiveName: archiveName.isEmpty ? nil : archiveName,
                splitSizeMB: splitSize,
                password: password.isEmpty ? nil : password,
                conflictPolicy: nil,
                sanitizeForWindows: sanitizeForWindows
            )

        case .extract:
            guard selectedInputs.count == 1 else {
                throw ArchiveError(code: .engineFailure, message: "解压仅支持一个压缩包输入。")
            }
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

    private func quickActionSelection(_ action: MenuBarQuickAction) throws -> (paths: [String], outputPath: String) {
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
            return (panel.urls.map(\.path), settings.defaultOutputPath)

        case .quickExtract:
            let archivePanel = NSOpenPanel()
            archivePanel.canChooseFiles = true
            archivePanel.canChooseDirectories = false
            archivePanel.allowsMultipleSelection = false
            archivePanel.allowedContentTypes = [.archive]
            guard archivePanel.runModal() == .OK, let archive = archivePanel.url else {
                return ([], settings.defaultOutputPath)
            }

            let outputPanel = NSOpenPanel()
            outputPanel.canChooseFiles = false
            outputPanel.canChooseDirectories = true
            outputPanel.canCreateDirectories = true
            outputPanel.allowsMultipleSelection = false
            guard outputPanel.runModal() == .OK, let output = outputPanel.url else {
                return ([], settings.defaultOutputPath)
            }
            return ([archive.path], output.path)

        case .openMainWindow:
            openMainWindow()
            return ([], settings.defaultOutputPath)
        }
    }

    private func mergeInputs(_ paths: [String]) {
        var set = Set(selectedInputs)
        for path in paths where !path.isEmpty {
            set.insert(path)
        }
        selectedInputs = Array(set).sorted()
    }

    private func resolveCLIPathForQuickActions() throws -> String {
        let fileManager = FileManager.default
        var candidates: [String] = []

        func appendCandidate(_ path: String) {
            guard !path.isEmpty, !candidates.contains(path) else { return }
            candidates.append(path)
        }

        let bundleCLI = Bundle.main.bundleURL
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("MacOS", isDirectory: true)
            .appendingPathComponent("hutong-zip-cli", isDirectory: false)
            .path
        appendCandidate(bundleCLI)

        let executableDir = URL(fileURLWithPath: CommandLine.arguments[0], isDirectory: false)
            .deletingLastPathComponent()
        appendCandidate(executableDir.appendingPathComponent("hutong-zip", isDirectory: false).path)

        let workingDirectory = URL(fileURLWithPath: fileManager.currentDirectoryPath, isDirectory: true)
        let packageRoot = locatePackageRoot(startingAt: executableDir) ?? locatePackageRoot(startingAt: workingDirectory)
        if let packageRoot {
            appendCandidate(packageRoot.appendingPathComponent(".build/debug/hutong-zip", isDirectory: false).path)
            appendCandidate(packageRoot.appendingPathComponent(".build/release/hutong-zip", isDirectory: false).path)
            appendCandidate(packageRoot.appendingPathComponent(".build/arm64-apple-macosx/debug/hutong-zip", isDirectory: false).path)
            appendCandidate(packageRoot.appendingPathComponent(".build/x86_64-apple-macosx/debug/hutong-zip", isDirectory: false).path)
            if let binPath = try swiftBuildBinPath(packageRoot: packageRoot) {
                appendCandidate(URL(fileURLWithPath: binPath, isDirectory: true).appendingPathComponent("hutong-zip", isDirectory: false).path)
            }
        }

        for candidate in candidates where fileManager.isExecutableFile(atPath: candidate) {
            return candidate
        }

        if let packageRoot,
           let builtCLI = try buildCLIForQuickActions(packageRoot: packageRoot) {
            return builtCLI
        }

        throw ArchiveError(code: .engineFailure, message: "未找到可用 CLI。可先运行 swift build --product hutong-zip（开发环境）或 scripts/package_app.sh（打包产物）后再安装快速操作。")
    }

    private func locatePackageRoot(startingAt url: URL) -> URL? {
        let fileManager = FileManager.default
        var current = url.standardizedFileURL
        if !current.hasDirectoryPath {
            current.deleteLastPathComponent()
        }

        while true {
            if fileManager.fileExists(atPath: current.appendingPathComponent("Package.swift", isDirectory: false).path) {
                return current
            }
            let parent = current.deletingLastPathComponent()
            if parent.path == current.path {
                return nil
            }
            current = parent
        }
    }

    private func buildCLIForQuickActions(packageRoot: URL) throws -> String? {
        let buildResult = try runCommand(
            executable: "/usr/bin/env",
            arguments: ["swift", "build", "--product", "hutong-zip"],
            workingDirectory: packageRoot
        )
        guard buildResult.status == 0,
              let binPath = try swiftBuildBinPath(packageRoot: packageRoot) else {
            return nil
        }

        let cliPath = URL(fileURLWithPath: binPath, isDirectory: true)
            .appendingPathComponent("hutong-zip", isDirectory: false)
            .path
        return FileManager.default.isExecutableFile(atPath: cliPath) ? cliPath : nil
    }

    private func swiftBuildBinPath(packageRoot: URL) throws -> String? {
        let result = try runCommand(
            executable: "/usr/bin/env",
            arguments: ["swift", "build", "--product", "hutong-zip", "--show-bin-path"],
            workingDirectory: packageRoot
        )
        guard result.status == 0 else {
            return nil
        }

        let output = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return output.isEmpty ? nil : output
    }

    private func runCommand(
        executable: String,
        arguments: [String],
        workingDirectory: URL
    ) throws -> (status: Int32, stdout: String, stderr: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable, isDirectory: false)
        process.arguments = arguments
        process.currentDirectoryURL = workingDirectory

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        do {
            try process.run()
        } catch {
            throw ArchiveError(code: .engineFailure, message: "无法执行命令：\(arguments.joined(separator: " "))")
        }
        process.waitUntilExit()

        let stdout = String(data: stdoutPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let stderr = String(data: stderrPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        return (process.terminationStatus, stdout, stderr)
    }

    private func startPolling() {
        pollingTask = Task {
            while !Task.isCancelled {
                do {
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

    private func recoverOrphanedTasksAtStartup() {
        let cutoff = Date().addingTimeInterval(-staleTaskRecoveryGraceSeconds)
        Task {
            do {
                _ = try await orchestrator.recoverOrphanedTasks(updatedBefore: cutoff)
                try await refreshTasksOnce()
            } catch {
                present(error)
            }
        }
    }

    private func refreshTasksOnce() async throws {
        let latest = try await orchestrator.recentTasks(limit: 200)
        let previous = previousTaskState

        tasks = latest
        previousTaskState = Dictionary(uniqueKeysWithValues: latest.map { ($0.id, $0.state) })

        for task in latest {
            let oldState = previous[task.id]
            guard oldState == .running || oldState == .pending else { continue }
            if task.state == .success {
                notify(title: "任务成功", body: "\(task.operation.rawValue) 已完成")
            }
            if task.state == .failed {
                let body = task.error.map { "[\($0.code.rawValue)] \($0.message)" } ?? "任务失败"
                notify(title: "任务失败", body: body)
            }
        }

        if let currentLogTaskID {
            selectedTaskLogs = try await orchestrator.taskLogs(taskID: currentLogTaskID)
        }
    }

    private func notify(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default

        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    private func present(_ error: Error) {
        if let archiveError = error as? ArchiveError {
            errorMessage = "[\(archiveError.code.rawValue)] \(archiveError.message)"
        } else {
            errorMessage = error.localizedDescription
        }
    }
}

private enum FinderQuickActionInstaller {
    private struct QuickActionDefinition {
        let workflowName: String
        let menuTitle: String
        let bundleIdentifier: String
        let commandScript: String
    }

    static func install(cliPath: String) throws -> [String] {
        let servicesDirectory = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Services", isDirectory: true)
        try FileManager.default.createDirectory(at: servicesDirectory, withIntermediateDirectories: true)

        let definitions = quickActionDefinitions(cliPath: cliPath)
        for definition in definitions {
            try install(definition: definition, in: servicesDirectory)
        }

        flushServiceRegistry()
        return definitions.map(\.menuTitle)
    }

    private static func install(definition: QuickActionDefinition, in servicesDirectory: URL) throws {
        let workflowURL = servicesDirectory.appendingPathComponent("\(definition.workflowName).workflow", isDirectory: true)
        if FileManager.default.fileExists(atPath: workflowURL.path) {
            try FileManager.default.removeItem(at: workflowURL)
        }

        let contentsURL = workflowURL.appendingPathComponent("Contents", isDirectory: true)
        let resourcesURL = contentsURL.appendingPathComponent("Resources", isDirectory: true)
        try FileManager.default.createDirectory(at: resourcesURL, withIntermediateDirectories: true)

        let info = infoPlist(definition: definition)
        let document = documentPlist(commandScript: definition.commandScript)

        try writePlist(info, to: contentsURL.appendingPathComponent("Info.plist", isDirectory: false))
        try writePlist(document, to: resourcesURL.appendingPathComponent("document.wflow", isDirectory: false))
    }

    private static func infoPlist(definition: QuickActionDefinition) -> [String: Any] {
        [
            "CFBundleDevelopmentRegion": "zh_CN",
            "CFBundleIdentifier": definition.bundleIdentifier,
            "CFBundleName": definition.workflowName,
            "CFBundleShortVersionString": "1.0",
            "NSServices": [[
                "NSMenuItem": ["default": definition.menuTitle],
                "NSMessage": "runWorkflowAsService",
                "NSRequiredContext": ["NSApplicationIdentifier": "com.apple.finder"],
                "NSSendFileTypes": ["public.item"]
            ]]
        ]
    }

    private static func documentPlist(commandScript: String) -> [String: Any] {
        let actionUUID = UUID().uuidString
        let inputUUID = UUID().uuidString
        let outputUUID = UUID().uuidString

        let action: [String: Any] = [
            "ActionBundlePath": "/System/Library/Automator/Run Shell Script.action",
            "ActionName": "Run Shell Script",
            "ActionParameters": [
                "CheckedForUserDefaultShell": false,
                "COMMAND_STRING": commandScript,
                "inputMethod": 0,
                "shell": "/bin/zsh",
                "source": ""
            ],
            "AMAccepts": [
                "Container": "List",
                "Optional": false,
                "Types": ["com.apple.cocoa.path"]
            ],
            "AMActionVersion": "2.0.3",
            "AMApplication": ["Automator"],
            "AMParameterProperties": [
                "CheckedForUserDefaultShell": [:],
                "COMMAND_STRING": [:],
                "inputMethod": [:],
                "shell": [:],
                "source": [:]
            ],
            "AMProvides": [
                "Container": "List",
                "Types": ["com.apple.cocoa.path"]
            ],
            "BundleIdentifier": "com.apple.RunShellScript",
            "CFBundleVersion": "2.0.3",
            "CanShowSelectedItemsWhenRun": false,
            "CanShowWhenRun": false,
            "Category": ["AMCategoryUtilities"],
            "Class Name": "RunShellScriptAction",
            "InputUUID": inputUUID,
            "OutputUUID": outputUUID,
            "UUID": actionUUID
        ]

        return [
            "AMApplicationBuild": "346",
            "AMApplicationVersion": "2.3",
            "AMDocumentVersion": "2",
            "actions": [["action": action, "isViewVisible": true]],
            "connectors": [:],
            "state": ["AMLogTabViewSelectedIndex": 0],
            "workflowMetaData": [
                "serviceApplicationBundleID": "com.apple.finder",
                "serviceApplicationPath": "/System/Library/CoreServices/Finder.app",
                "serviceInputTypeIdentifier": "com.apple.Automator.fileSystemObject",
                "serviceOutputTypeIdentifier": "com.apple.Automator.nothing",
                "serviceProcessesInput": 0,
                "workflowTypeIdentifier": "com.apple.Automator.servicesMenu"
            ]
        ]
    }

    private static func writePlist(_ object: Any, to url: URL) throws {
        let data = try PropertyListSerialization.data(fromPropertyList: object, format: .xml, options: 0)
        try data.write(to: url, options: .atomic)
    }

    private static func quickActionDefinitions(cliPath: String) -> [QuickActionDefinition] {
        let quotedCLI = cliPath.replacingOccurrences(of: "\"", with: "\\\"")
        let sharedPrelude = """
        set -euo pipefail
        /usr/bin/open -gj -b "com.hutong.zip" >/dev/null 2>&1 || true
        cli="\(quotedCLI)"
        if [[ ! -x "$cli" ]]; then
          echo "hutong-zip-cli 不可执行: $cli" >&2
          exit 1
        fi
        paths=()
        while IFS= read -r line; do
          [[ -n "$line" ]] && paths+=("$line")
        done
        if (( ${#paths[@]} == 0 )); then
          exit 0
        fi
        """

        let compressZip = """
        \(sharedPrelude)
        out_dir="$(dirname "${paths[1]}")"
        "$cli" compress --format zip --output "$out_dir" "${paths[@]}"
        """

        let compress7z = """
        \(sharedPrelude)
        out_dir="$(dirname "${paths[1]}")"
        "$cli" compress --format 7z --output "$out_dir" "${paths[@]}"
        """

        let extractHere = """
        \(sharedPrelude)
        for archive in "${paths[@]}"; do
          out_dir="$(dirname "$archive")"
          "$cli" extract --output "$out_dir" "$archive"
        done
        """

        return [
            QuickActionDefinition(
                workflowName: "HutongZip-压缩为ZIP",
                menuTitle: "HutongZip 压缩为 ZIP",
                bundleIdentifier: "com.hutong.zip.quickaction.compresszip",
                commandScript: compressZip
            ),
            QuickActionDefinition(
                workflowName: "HutongZip-压缩为7z",
                menuTitle: "HutongZip 压缩为 7z",
                bundleIdentifier: "com.hutong.zip.quickaction.compress7z",
                commandScript: compress7z
            ),
            QuickActionDefinition(
                workflowName: "HutongZip-解压到当前目录",
                menuTitle: "HutongZip 解压到当前目录",
                bundleIdentifier: "com.hutong.zip.quickaction.extracthere",
                commandScript: extractHere
            )
        ]
    }

    private static func flushServiceRegistry() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/System/Library/CoreServices/pbs")
        process.arguments = ["-flush"]
        try? process.run()
        process.waitUntilExit()
    }
}

struct MainWindowView: View {
    @EnvironmentObject private var model: DesktopAppModel

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.97, green: 0.98, blue: 0.99),
                    Color(red: 0.95, green: 0.96, blue: 0.98),
                    Color(red: 0.96, green: 0.97, blue: 0.99)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()
            RadialGradient(colors: [Color.white.opacity(0.30), .clear], center: .topTrailing, startRadius: 20, endRadius: 420)
                .ignoresSafeArea()
            RadialGradient(colors: [Color(red: 0.88, green: 0.91, blue: 0.95).opacity(0.12), .clear], center: .bottomLeading, startRadius: 20, endRadius: 480)
                .ignoresSafeArea()

            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top, spacing: 12) {
                    inputPanel
                    parameterPanel
                }

                tasksPanel

                if model.currentLogTaskID != nil {
                    logsPanel
                }
            }
        }
        .padding(16)
        .tint(GlassTheme.highlight)
        .preferredColorScheme(.light)
        .alert("操作失败", isPresented: Binding(
            get: { model.errorMessage != nil },
            set: { if !$0 { model.errorMessage = nil } }
        )) {
            Button("确定", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    private var inputPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("输入文件")
                .font(.headline)
                .foregroundStyle(GlassTheme.textPrimary)

            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    if model.selectedInputs.isEmpty {
                        Text("暂无输入文件")
                            .font(.caption)
                            .foregroundStyle(GlassTheme.textMuted)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 6)
                    } else {
                        ForEach(model.selectedInputs, id: \.self) { path in
                            Text(path)
                                .font(.callout)
                                .foregroundStyle(GlassTheme.textPrimary)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(GlassTheme.deepPanel.opacity(0.62))
                                )
                        }
                    }
                }
                .padding(8)
            }
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(GlassTheme.deepPanel.opacity(0.50))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(GlassTheme.borderSoft, lineWidth: 1)
                    )
            )
            .frame(minWidth: 420, minHeight: 210)

            HStack {
                Button("选择文件/文件夹") { model.addInputItems() }
                Button("选择压缩包") { model.chooseSingleArchive() }
                Button("清空") { model.clearInputs() }
            }

            Text("支持拖拽文件到列表区域")
                .font(.caption)
                .foregroundStyle(GlassTheme.textMuted)
        }
        .padding(12)
        .background(panelCardBackground)
        .onDrop(of: [UTType.fileURL.identifier], isTargeted: nil, perform: model.handleDrop)
    }

    private var parameterPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("参数")
                .font(.headline)
                .foregroundStyle(GlassTheme.textPrimary)

            Picker("操作", selection: $model.operation) {
                Text("压缩").tag(TaskOperation.compress)
                Text("解压").tag(TaskOperation.extract)
            }
            .pickerStyle(.segmented)

            if model.operation == .compress {
                Picker("格式", selection: $model.format) {
                    Text("ZIP").tag(ArchiveFormat.zip)
                    Text("7z").tag(ArchiveFormat.sevenZip)
                }

                TextField("压缩包名称（可选）", text: $model.archiveName)
                TextField("分卷大小 MB（可选，>=1）", text: $model.splitSizeText)
                SecureField("密码（可选）", text: $model.password)
                Toggle("Windows 兼容净化", isOn: $model.sanitizeForWindows)
            } else {
                Picker("冲突策略", selection: $model.conflictPolicy) {
                    Text("跳过").tag(ConflictPolicy.skip)
                    Text("覆盖").tag(ConflictPolicy.overwrite)
                    Text("重命名").tag(ConflictPolicy.rename)
                }
                SecureField("密码（可选）", text: $model.password)
            }

            HStack {
                TextField("输出目录", text: $model.outputPath)
                Button("浏览") { model.chooseOutputDirectory() }
            }

            HStack {
                Button("开始任务") { model.submitCurrentTask() }
                    .buttonStyle(.borderedProminent)

                Button("安装右键快速操作（3项）") { model.installFinderQuickActions() }
                    .buttonStyle(.bordered)
            }

            if let quickActionInstallMessage = model.quickActionInstallMessage {
                Text(quickActionInstallMessage)
                    .font(.caption)
                    .foregroundStyle(GlassTheme.textMuted)
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding(12)
        .background(panelCardBackground)
    }

    private var tasksPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("任务列表")
                .font(.headline)
                .foregroundStyle(GlassTheme.textPrimary)

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if model.tasks.isEmpty {
                        Text("暂无任务")
                            .font(.caption)
                            .foregroundStyle(GlassTheme.textMuted)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                    } else {
                        ForEach(model.tasks, id: \.id) { task in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(taskDisplayTitle(for: task))
                                        .font(.callout.weight(.medium))
                                        .foregroundStyle(GlassTheme.textPrimary)
                                        .lineLimit(1)
                                    Spacer()
                                    Text(task.state.rawValue.uppercased())
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(color(for: task.state))
                                }

                                HStack(spacing: 8) {
                                    Text("ID \(String(task.id.uuidString.prefix(8)))")
                                    Text("输出 \(task.request.outputPath)")
                                        .lineLimit(1)
                                }
                                .font(.caption)
                                .foregroundStyle(GlassTheme.textMuted)

                                TechProgressBar(
                                    progress: progressValue(for: task.state, progress: task.progress),
                                    tint: color(for: task.state)
                                )

                                HStack {
                                    Text(taskActionSummary(for: task))
                                        .font(.caption)
                                        .foregroundStyle(GlassTheme.textSecondary)
                                    if let error = task.error {
                                        Text("[\(error.code.rawValue)] \(error.message)")
                                            .font(.caption)
                                            .foregroundStyle(Color(red: 0.72, green: 0.36, blue: 0.38))
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    if task.state == .running { Button("取消") { model.cancel(taskID: task.id) } }
                                    if task.state == .failed || task.state == .canceled { Button("重试") { model.retry(taskID: task.id) } }
                                    if task.state != .running { Button("清空") { model.clearTask(taskID: task.id) } }
                                    Button("日志") { model.loadLogs(taskID: task.id) }
                                }
                            }
                            .padding(.vertical, 8)
                            .padding(.horizontal, 10)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(GlassTheme.deepPanel.opacity(0.54))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .stroke(GlassTheme.borderSoft, lineWidth: 1)
                                    )
                            )
                        }
                    }
                }
                .padding(8)
            }
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(GlassTheme.deepPanel.opacity(0.50))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(GlassTheme.borderSoft, lineWidth: 1)
                    )
            )
            .frame(minHeight: 240)
        }
    }

    private var logsPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("任务日志")
                    .font(.headline)
                    .foregroundStyle(GlassTheme.textPrimary)
                if let taskID = model.currentLogTaskID {
                    Text("ID \(String(taskID.uuidString.prefix(8)))")
                        .font(.caption.monospaced())
                        .foregroundStyle(GlassTheme.textMuted)
                }
                Spacer()
                Button("清空日志") { model.clearCurrentTaskLogs() }
                    .buttonStyle(.bordered)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    if model.selectedTaskLogs.isEmpty {
                        Text("暂无日志")
                            .font(.caption)
                            .foregroundStyle(GlassTheme.textMuted)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        ForEach(Array(model.selectedTaskLogs.enumerated()), id: \.offset) { _, entry in
                            Text("[\(entry.timestamp.ISO8601Format())] \(entry.message)")
                                .font(.caption.monospaced())
                                .foregroundStyle(GlassTheme.textSecondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }
            .frame(height: 140)
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(GlassTheme.deepPanel.opacity(0.48))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(GlassTheme.borderSoft, lineWidth: 1)
                    )
            )
        }
        .padding(12)
        .background(panelCardBackground)
    }

    private func color(for state: TaskState) -> Color {
        switch state {
        case .pending: return Color(red: 0.52, green: 0.58, blue: 0.66)
        case .running: return GlassTheme.highlight
        case .success: return Color(red: 0.34, green: 0.56, blue: 0.40)
        case .failed: return Color(red: 0.72, green: 0.40, blue: 0.42)
        case .canceled: return Color(red: 0.66, green: 0.53, blue: 0.36)
        }
    }

    private func progressValue(for state: TaskState, progress: Double) -> Double {
        let clamped = min(max(progress, 0), 1)
        switch state {
        case .pending: return max(clamped, 0.02)
        case .success: return 1
        default: return clamped
        }
    }

    private func taskDisplayTitle(for task: ArchiveTaskRecord) -> String {
        switch task.operation {
        case .compress:
            let format = task.request.format?.rawValue ?? "zip"
            let name: String
            if let archiveName = task.request.archiveName?.trimmingCharacters(in: .whitespacesAndNewlines), !archiveName.isEmpty {
                name = archiveName
            } else if task.request.inputPaths.count == 1, let first = task.request.inputPaths.first {
                name = URL(fileURLWithPath: first).deletingPathExtension().lastPathComponent
            } else {
                name = "多文件归档"
            }
            return "\(name).\(format)"
        case .extract:
            if let first = task.request.inputPaths.first { return URL(fileURLWithPath: first).lastPathComponent }
            return "解压任务"
        }
    }

    private func taskActionSummary(for task: ArchiveTaskRecord) -> String {
        switch task.operation {
        case .compress:
            let count = task.request.inputPaths.count
            return count <= 1 ? "compress" : "compress (\(count) items)"
        case .extract:
            return "extract"
        }
    }

    private var panelCardBackground: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(Color.white.opacity(0.76))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.white.opacity(0.26))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(GlassTheme.borderSoft, lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.05), radius: 6, x: 0, y: 2)
    }
}

struct SettingsPanelView: View {
    @EnvironmentObject private var model: DesktopAppModel
    @State private var draftFormat: ArchiveFormat = .zip
    @State private var draftSplitSize = ""
    @State private var draftOutputPath = ""
    @State private var draftSanitize = true

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.97, green: 0.98, blue: 0.99),
                    Color(red: 0.95, green: 0.96, blue: 0.98)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()
            Form {
                Picker("默认格式", selection: $draftFormat) {
                    Text("ZIP").tag(ArchiveFormat.zip)
                    Text("7z").tag(ArchiveFormat.sevenZip)
                }

                TextField("默认分卷大小 (MB)", text: $draftSplitSize)

                HStack {
                    TextField("默认输出目录", text: $draftOutputPath)
                    Button("浏览") { chooseDirectory() }
                }

                Toggle("默认开启 Windows 兼容净化", isOn: $draftSanitize)

                Button("保存设置") {
                    let raw = draftSplitSize.trimmingCharacters(in: .whitespacesAndNewlines)
                    let split: Int?
                    if raw.isEmpty {
                        split = nil
                    } else if let parsed = Int(raw), parsed >= 1 {
                        split = parsed
                    } else {
                        model.errorMessage = "默认分卷大小需为 >= 1 的整数，或留空表示不分卷。"
                        return
                    }
                    model.updateSettings(
                        format: draftFormat,
                        splitSize: split,
                        outputPath: draftOutputPath,
                        sanitize: draftSanitize
                    )
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.white.opacity(0.82))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color.white.opacity(0.20))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(GlassTheme.borderSoft, lineWidth: 1)
                    )
            )
            .padding(18)
        }
        .frame(width: 520)
        .tint(GlassTheme.highlight)
        .preferredColorScheme(.light)
        .onAppear {
            draftFormat = model.settings.defaultFormat
            draftSplitSize = model.settings.defaultSplitSizeMB.map(String.init) ?? ""
            draftOutputPath = model.settings.defaultOutputPath
            draftSanitize = model.settings.sanitizeForWindows
        }
    }

    private func chooseDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            draftOutputPath = url.path
        }
    }
}

@MainActor
final class MenuBarController: NSObject, NSMenuDelegate {
    weak var model: DesktopAppModel?

    private let statusItem: NSStatusItem
    private let menu: NSMenu
    private var refreshTimer: Timer?
    private let recentMenu = NSMenu(title: "最近任务")
    private var recentTaskViews: [UUID: RecentTaskMenuItemView] = [:]
    private var recentTaskOrder: [UUID] = []

    init(model: DesktopAppModel) {
        self.model = model
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.menu = NSMenu(title: "Hutong Zip")
        super.init()

        statusItem.button?.title = "HZip"
        menu.delegate = self
        statusItem.menu = menu
    }

    func menuWillOpen(_ menu: NSMenu) {
        rebuildMenu()
        startRefreshTimer()
    }

    func menuDidClose(_ menu: NSMenu) {
        stopRefreshTimer()
    }

    private func rebuildMenu() {
        menu.removeAllItems()

        menu.addItem(makeItem("快速压缩为 ZIP", #selector(quickCompressZip)))
        menu.addItem(makeItem("快速压缩为 7z", #selector(quickCompress7z)))
        menu.addItem(makeItem("快速解压", #selector(quickExtract)))
        menu.addItem(.separator())

        let recentRoot = NSMenuItem(title: "最近任务", action: nil, keyEquivalent: "")
        rebuildRecentMenu()
        recentRoot.submenu = recentMenu
        menu.addItem(recentRoot)

        menu.addItem(.separator())
        menu.addItem(makeItem("打开主窗口", #selector(openMainWindow)))
        menu.addItem(makeItem("退出", #selector(quitApp)))
    }

    private func rebuildRecentMenu() {
        recentMenu.removeAllItems()
        recentTaskViews.removeAll()
        recentTaskOrder.removeAll()

        guard let tasks = model?.tasks.prefix(8), !tasks.isEmpty else {
            recentMenu.addItem(NSMenuItem(title: "暂无任务", action: nil, keyEquivalent: ""))
            return
        }

        for task in tasks {
            let item = NSMenuItem(title: "", action: nil, keyEquivalent: "")
            let taskView = RecentTaskMenuItemView()
            taskView.update(task: task)
            item.view = taskView
            recentMenu.addItem(item)
            recentTaskViews[task.id] = taskView
            recentTaskOrder.append(task.id)
        }
    }

    private func refreshRecentMenuProgress() {
        guard let tasks = model?.tasks.prefix(8) else {
            return
        }

        let taskList = Array(tasks)
        let ids = taskList.map(\.id)
        guard ids == recentTaskOrder else {
            rebuildRecentMenu()
            return
        }

        for task in taskList {
            recentTaskViews[task.id]?.update(task: task)
        }
    }

    private func startRefreshTimer() {
        stopRefreshTimer()
        refreshTimer = Timer.scheduledTimer(
            timeInterval: 0.5,
            target: self,
            selector: #selector(handleRefreshTimer),
            userInfo: nil,
            repeats: true
        )
    }

    private func stopRefreshTimer() {
        refreshTimer?.invalidate()
        refreshTimer = nil
    }

    @objc private func handleRefreshTimer() {
        refreshRecentMenuProgress()
    }

    private func makeItem(_ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    @objc private func quickCompressZip() {
        model?.runQuickMenuAction(.quickCompressZip)
    }

    @objc private func quickCompress7z() {
        model?.runQuickMenuAction(.quickCompress7z)
    }

    @objc private func quickExtract() {
        model?.runQuickMenuAction(.quickExtract)
    }

    @objc private func openMainWindow() {
        model?.openMainWindow()
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}

private final class RecentTaskMenuItemView: NSView {
    private let titleField = NSTextField(labelWithString: "")
    private let progressField = NSTextField(labelWithString: "")
    private let progressBar = NSProgressIndicator()

    override init(frame frameRect: NSRect) {
        super.init(frame: NSRect(x: 0, y: 0, width: 300, height: 46))
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor(calibratedRed: 0.97, green: 0.98, blue: 0.99, alpha: 0.96).cgColor
        layer?.borderWidth = 1
        layer?.borderColor = NSColor(calibratedRed: 0.76, green: 0.80, blue: 0.85, alpha: 0.75).cgColor

        titleField.font = .systemFont(ofSize: 12, weight: .medium)
        titleField.lineBreakMode = .byTruncatingMiddle
        titleField.textColor = NSColor(calibratedRed: 0.20, green: 0.24, blue: 0.29, alpha: 1)

        progressField.font = .systemFont(ofSize: 11)
        progressField.textColor = NSColor(calibratedRed: 0.38, green: 0.45, blue: 0.53, alpha: 0.95)

        progressBar.minValue = 0
        progressBar.maxValue = 1
        progressBar.isIndeterminate = false
        progressBar.controlSize = .small
        progressBar.style = .bar
        progressBar.isBezeled = false

        addSubview(titleField)
        addSubview(progressField)
        addSubview(progressBar)
    }

    override func layout() {
        super.layout()
        let contentWidth = bounds.width - 16
        titleField.frame = NSRect(x: 8, y: bounds.height - 18, width: contentWidth, height: 14)
        progressField.frame = NSRect(x: 8, y: bounds.height - 33, width: contentWidth, height: 12)
        progressBar.frame = NSRect(x: 8, y: 6, width: contentWidth, height: 10)
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: 300, height: 46)
    }

    func update(task: ArchiveTaskRecord) {
        let shortID = String(task.id.uuidString.prefix(8))
        let opText = task.operation == .compress ? "压缩" : "解压"
        let clampedProgress = min(max(task.progress, 0), 1)

        titleField.stringValue = "\(opText)  \(shortID)"
        progressField.stringValue = "\(task.state.rawValue.uppercased())  \(Int(clampedProgress * 100))%"
        progressBar.doubleValue = progressValue(for: task.state, progress: clampedProgress)
    }

    private func progressValue(for state: TaskState, progress: Double) -> Double {
        switch state {
        case .success:
            return 1
        case .pending:
            return max(progress, 0.02)
        default:
            return progress
        }
    }
}

@MainActor
private final class ProgressHUDController {
    weak var model: DesktopAppModel? {
        didSet { bindModelUpdates() }
    }

    private var tasksObserver: AnyCancellable?
    private let panel: NSPanel
    private let contentView = ProgressHUDView()
    private let completionGraceSeconds: TimeInterval = 2.0

    init(model: DesktopAppModel) {
        self.model = model
        self.panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 340, height: 112),
            styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        configurePanel()
        bindModelUpdates()
        update(with: model.tasks)
    }

    private func configurePanel() {
        panel.title = "HutongZip 任务进度"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        panel.contentView = contentView
    }

    private func bindModelUpdates() {
        tasksObserver = nil
        guard let model else {
            panel.orderOut(nil)
            return
        }

        tasksObserver = model.$tasks
            .receive(on: RunLoop.main)
            .sink { [weak self] tasks in
                self?.update(with: tasks)
            }
    }

    private func update(with tasks: [ArchiveTaskRecord]) {
        let activeTasks = tasks.filter { $0.state == .running || $0.state == .pending }

        if let primary = activeTasks.first {
            show(primaryTask: primary, activeCount: activeTasks.count, isActive: true)
            return
        }

        let now = Date()
        if let justFinished = tasks.first(where: {
            ($0.state == .success || $0.state == .failed || $0.state == .canceled)
            && now.timeIntervalSince($0.updatedAt) <= completionGraceSeconds
        }) {
            show(primaryTask: justFinished, activeCount: 1, isActive: false)
            return
        }

        panel.orderOut(nil)
    }

    private func show(primaryTask: ArchiveTaskRecord, activeCount: Int, isActive: Bool) {
        guard shouldShowPanel else {
            panel.orderOut(nil)
            return
        }

        contentView.update(primaryTask: primaryTask, activeCount: activeCount, isActive: isActive)
        placePanel()
        NSApp.unhideWithoutActivation()
        panel.orderFrontRegardless()
    }

    private var shouldShowPanel: Bool {
        true
    }

    private func placePanel() {
        guard let screen = NSApp.keyWindow?.screen ?? NSScreen.main ?? NSScreen.screens.first else {
            return
        }
        let visible = screen.visibleFrame
        let size = panel.frame.size
        let x = visible.maxX - size.width - 18
        let y = visible.minY + 36
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }
}

private final class ProgressHUDView: NSView {
    private let titleField = NSTextField(labelWithString: "后台任务进行中")
    private let detailField = NSTextField(labelWithString: "")
    private let progressBar = NSProgressIndicator()
    private let glowGradient = CAGradientLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: NSRect(x: 0, y: 0, width: 340, height: 112))
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        wantsLayer = true
        layer?.cornerRadius = 14
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor(calibratedRed: 0.97, green: 0.98, blue: 0.99, alpha: 0.97).cgColor
        layer?.borderWidth = 1
        layer?.borderColor = NSColor(calibratedRed: 0.76, green: 0.80, blue: 0.85, alpha: 0.75).cgColor

        glowGradient.colors = [
            NSColor(calibratedRed: 0.80, green: 0.84, blue: 0.90, alpha: 0.10).cgColor,
            NSColor.clear.cgColor
        ]
        glowGradient.startPoint = CGPoint(x: 0, y: 1)
        glowGradient.endPoint = CGPoint(x: 1, y: 0)
        layer?.insertSublayer(glowGradient, at: 0)

        titleField.font = .systemFont(ofSize: 14, weight: .semibold)
        titleField.textColor = NSColor(calibratedRed: 0.20, green: 0.24, blue: 0.29, alpha: 1)

        detailField.font = .systemFont(ofSize: 12)
        detailField.textColor = NSColor(calibratedRed: 0.37, green: 0.45, blue: 0.52, alpha: 0.95)
        detailField.lineBreakMode = .byTruncatingMiddle

        progressBar.minValue = 0
        progressBar.maxValue = 1
        progressBar.isIndeterminate = false
        progressBar.controlSize = .regular
        progressBar.style = .bar
        progressBar.isBezeled = false

        addSubview(titleField)
        addSubview(detailField)
        addSubview(progressBar)
    }

    override func layout() {
        super.layout()
        glowGradient.frame = bounds
        let width = bounds.width - 24
        titleField.frame = NSRect(x: 12, y: bounds.height - 34, width: width, height: 18)
        detailField.frame = NSRect(x: 12, y: bounds.height - 56, width: width, height: 16)
        progressBar.frame = NSRect(x: 12, y: 20, width: width, height: 16)
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: 340, height: 112)
    }

    func update(primaryTask: ArchiveTaskRecord, activeCount: Int, isActive: Bool) {
        let operation = primaryTask.operation == .compress ? "压缩" : "解压"
        let progress = min(max(primaryTask.progress, 0), 1)
        let percent = Int(progress * 100)
        let stateText = displayStateText(for: primaryTask.state)
        let suffix = activeCount > 1 ? "，另外 \(activeCount - 1) 个任务进行中" : ""
        let taskName = taskDisplayName(for: primaryTask)
        let destination = URL(fileURLWithPath: primaryTask.request.outputPath).lastPathComponent

        if isActive {
            titleField.stringValue = "后台\(operation)中\(suffix)"
        } else {
            titleField.stringValue = "后台\(operation)\(stateText)"
        }
        detailField.stringValue =
            "\(taskName) -> \(destination)  \(primaryTask.state.rawValue.uppercased())  \(String(primaryTask.id.uuidString.prefix(8)))  \(percent)%"
        progressBar.doubleValue = progressValue(for: primaryTask.state, progress: progress)
    }

    private func taskDisplayName(for task: ArchiveTaskRecord) -> String {
        switch task.operation {
        case .extract:
            if let first = task.request.inputPaths.first {
                return URL(fileURLWithPath: first).lastPathComponent
            }
            return "解压任务"
        case .compress:
            let inputs = task.request.inputPaths
            if inputs.count == 1, let first = inputs.first {
                return URL(fileURLWithPath: first).lastPathComponent
            }
            if inputs.isEmpty {
                return "压缩任务"
            }
            return "\(URL(fileURLWithPath: inputs[0]).lastPathComponent) 等 \(inputs.count) 项"
        }
    }

    private func progressValue(for state: TaskState, progress: Double) -> Double {
        switch state {
        case .pending:
            return max(progress, 0.02)
        case .success:
            return 1
        default:
            return progress
        }
    }

    private func displayStateText(for state: TaskState) -> String {
        switch state {
        case .success:
            return "完成"
        case .failed:
            return "失败"
        case .canceled:
            return "已取消"
        case .pending:
            return "等待中"
        case .running:
            return "进行中"
        }
    }
}

private enum GlassTheme {
    static let highlight = Color(red: 0.31, green: 0.41, blue: 0.53)
    static let glow = Color(red: 0.74, green: 0.78, blue: 0.84)
    static let deepPanel = Color(red: 0.94, green: 0.96, blue: 0.98)
    static let borderSoft = Color(red: 0.76, green: 0.80, blue: 0.85).opacity(0.80)
    static let textPrimary = Color(red: 0.13, green: 0.17, blue: 0.22)
    static let textSecondary = Color(red: 0.27, green: 0.33, blue: 0.40)
    static let textMuted = Color(red: 0.40, green: 0.47, blue: 0.55)
}

private struct TechProgressBar: View {
    let progress: Double
    let tint: Color

    var body: some View {
        let clamped = min(max(progress, 0), 1)
        return GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color(red: 0.84, green: 0.87, blue: 0.91))
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [tint.opacity(0.86), GlassTheme.glow.opacity(0.70)],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(width: max(8, proxy.size.width * clamped))
                    .shadow(color: tint.opacity(0.10), radius: 1, x: 0, y: 1)
            }
        }
        .frame(height: 9)
    }
}
