import Foundation

public enum FinderQuickActionInstaller {
  private struct QuickActionDefinition {
    let workflowName: String
    let menuTitle: String
    let bundleIdentifier: String
    let commandScript: String
  }

  public static func manage(_ action: String) throws -> String {
    let fm = FileManager.default
    let root = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Services")
    let helper = Bundle.main.bundleURL.appendingPathComponent(
      "Contents/MacOS/hutong-zip-finder-action"
    ).path
    let status = try manage(action, root: root, helper: helper)
    if action != "check" { flushServiceRegistry() }
    return status
  }

  static func manage(_ action: String, root: URL, helper: String) throws -> String {
    let fm = FileManager.default
    let definitions = quickActionDefinitions(cliPath: helper)
    var count = 0
    var current = 0
    if action == "install" {
      guard fm.isExecutableFile(atPath: helper) else { throw CocoaError(.fileNoSuchFile) }
      try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }
    for definition in definitions {
      let url = root.appendingPathComponent(definition.workflowName + ".workflow")
      if fm.fileExists(atPath: url.path) {
        guard
          let info = NSDictionary(contentsOf: url.appendingPathComponent("Contents/Info.plist")),
          info["CFBundleIdentifier"] as? String == definition.bundleIdentifier
        else {
          throw ArchiveError(code: .engineFailure, message: "同名服务不属于 Hutong Zip，已保留。")
        }
        count += 1
        if action == "remove" {
          try fm.removeItem(at: url)
          continue
        }
        let doc = NSDictionary(
          contentsOf: url.appendingPathComponent("Contents/Resources/document.wflow"))
        let actions = doc?["actions"] as? [[String: Any]]
        let item = actions?.first?["action"] as? [String: Any]
        let params = item?["ActionParameters"] as? [String: Any]
        if params?["inputMethod"] as? Int == 1,
          params?["COMMAND_STRING"] as? String == definition.commandScript
            && fm.isExecutableFile(atPath: helper)
        {
          current += 1
          continue
        }
      }
      if action == "install" { try install(definition: definition, in: root) }
    }
    if action != "check" { return try manage("check", root: root, helper: helper) }
    if count == 0 { return "未安装" }
    if count < 3 { return "部分缺失 · 已安装 \(count)/3" }
    return current == 3 ? "已安装 3/3 · 请在系统设置中确认已启用" : "需要更新或修复"
  }

  private static func install(definition: QuickActionDefinition, in servicesDirectory: URL) throws {
    let workflowURL = servicesDirectory.appendingPathComponent(
      "\(definition.workflowName).workflow", isDirectory: true)
    let temporary = servicesDirectory.appendingPathComponent(".hutong-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: temporary) }
    let contentsURL = temporary.appendingPathComponent("Contents", isDirectory: true)
    let resourcesURL = contentsURL.appendingPathComponent("Resources", isDirectory: true)
    try FileManager.default.createDirectory(at: resourcesURL, withIntermediateDirectories: true)

    let info = infoPlist(definition: definition)
    let document = documentPlist(commandScript: definition.commandScript)

    try writePlist(info, to: contentsURL.appendingPathComponent("Info.plist", isDirectory: false))
    try writePlist(
      document, to: resourcesURL.appendingPathComponent("document.wflow", isDirectory: false))
    let fm = FileManager.default
    if fm.fileExists(atPath: workflowURL.path) {
      _ = try fm.replaceItemAt(workflowURL, withItemAt: temporary)
    } else {
      try fm.moveItem(at: temporary, to: workflowURL)
    }
  }

  private static func infoPlist(definition: QuickActionDefinition) -> [String: Any] {
    [
      "CFBundleDevelopmentRegion": "zh_CN",
      "CFBundleIdentifier": definition.bundleIdentifier,
      "CFBundleName": definition.workflowName,
      "CFBundleShortVersionString": "1.4.0",
      "NSServices": [
        [
          "NSMenuItem": ["default": definition.menuTitle],
          "NSMessage": "runWorkflowAsService",
          "NSRequiredContext": ["NSApplicationIdentifier": "com.apple.finder"],
          "NSSendFileTypes": ["public.item"],
        ]
      ],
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
        "inputMethod": 1,
        "shell": "/bin/zsh",
        "source": "",
      ],
      "AMAccepts": [
        "Container": "List",
        "Optional": false,
        "Types": ["com.apple.cocoa.path"],
      ],
      "AMActionVersion": "2.0.3",
      "AMApplication": ["Automator"],
      "AMParameterProperties": [
        "CheckedForUserDefaultShell": [:],
        "COMMAND_STRING": [:],
        "inputMethod": [:],
        "shell": [:],
        "source": [:],
      ],
      "AMProvides": [
        "Container": "List",
        "Types": ["com.apple.cocoa.path"],
      ],
      "BundleIdentifier": "com.apple.RunShellScript",
      "CFBundleVersion": "2.0.3",
      "CanShowSelectedItemsWhenRun": false,
      "CanShowWhenRun": false,
      "Category": ["AMCategoryUtilities"],
      "Class Name": "RunShellScriptAction",
      "InputUUID": inputUUID,
      "OutputUUID": outputUUID,
      "UUID": actionUUID,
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
        "workflowTypeIdentifier": "com.apple.Automator.servicesMenu",
      ],
    ]
  }

  private static func writePlist(_ object: Any, to url: URL) throws {
    let data = try PropertyListSerialization.data(
      fromPropertyList: object, format: .xml, options: 0)
    try data.write(to: url, options: .atomic)
  }

  private static func quickActionDefinitions(cliPath: String) -> [QuickActionDefinition] {
    let helper = "'" + cliPath.replacingOccurrences(of: "'", with: "'\\''") + "'"
    let compressZip = "exec \(helper) dispatch zip \"$@\""
    let compress7z = "exec \(helper) dispatch 7z \"$@\""
    let extractHere = "exec \(helper) dispatch extract \"$@\""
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
      ),
    ]
  }

  private static func flushServiceRegistry() {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/System/Library/CoreServices/pbs")
    process.arguments = ["-flush"]
    if (try? process.run()) != nil { process.waitUntilExit() }
  }
}
