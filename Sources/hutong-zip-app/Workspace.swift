import HutongZipCore
import SwiftUI
import UniformTypeIdentifiers

private struct Preset: Codable, Identifiable {
  var id: String
  var format: ArchiveFormat
  var split: String
  var clean: Bool
  var separate: Bool
}

struct MainWindowView: View {
  @EnvironmentObject var model: DesktopAppModel
  @State private var advanced = false
  @State private var hovering = false
  @State private var name = ""
  @AppStorage("archivePresets") private var saved = Data()
  @AppStorage("hideFinderTip") private var hideFinderTip = false
  private var presets: [Preset] { (try? JSONDecoder().decode([Preset].self, from: saved)) ?? [] }
  private var compress: Bool { model.operation == .compress }
  private var defaultName: String {
    guard model.selectedInputs.count == 1, let path = model.selectedInputs.first else {
      return "归档"
    }
    return URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Picker("操作", selection: $model.operation) {
          Text("压缩").tag(TaskOperation.compress)
          Text("解压").tag(TaskOperation.extract)
        }.pickerStyle(.segmented).labelsHidden().frame(width: 160)
        Spacer()
        if !hideFinderTip && model.quickActionInstallMessage?.hasPrefix("已安装") != true {
          Button("设置 Finder 快速操作") { model.showSettings() }.buttonStyle(.link)
          Button {
            hideFinderTip = true
          } label: {
            Image(systemName: "xmark")
          }.buttonStyle(.plain).accessibilityLabel("关闭提示")
        }
        Button {
          model.showSettings()
        } label: {
          Image(systemName: "gearshape")
        }.accessibilityLabel("设置")
      }
      inputs
      if compress { compression } else { extraction }
      HStack {
        Text("保存到").foregroundStyle(.secondary)
        TextField("输出目录", text: $model.outputPath)
        Button("浏览…") { model.chooseOutputDirectory() }
          .accessibilityLabel("浏览输出目录").accessibilityHint("打开文件夹选择器以设定压缩包保存位置")
      }
      DisclosureGroup(isExpanded: $advanced) {
        options
      } label: {
        HStack {
          Text("高级选项")
          Text(
            [
              model.password.isEmpty ? "" : "已填写密码",
              compress && model.sanitizeForWindows ? "Windows 兼容" : "",
              compress && !model.splitSizeText.isEmpty ? "分卷 \(model.splitSizeText) MB" : "",
            ]
            .filter { !$0.isEmpty }.joined(separator: " · ")
          ).font(.caption).foregroundStyle(.secondary)
        }
      }
      HStack {
        if let message = model.errorMessage {
          Text(message).foregroundColor(.red).lineLimit(2).textSelection(.enabled)
          Button("关闭") { model.errorMessage = nil }.buttonStyle(.link)
        } else {
          Text("已选 \(model.selectedInputs.count) 项").foregroundStyle(.secondary)
        }
        Spacer()
        Button(compress ? "开始压缩" : "开始解压") { model.submitCurrentTask() }
          .buttonStyle(.borderedProminent).controlSize(.large).keyboardShortcut(.defaultAction)
          .accessibilityHint("使用当前设置执行任务")
          .disabled(model.selectedInputs.isEmpty || model.outputPath.isEmpty)
      }
      Divider()
      HistoryView()
    }
    .padding(20).frame(minWidth: 710, minHeight: advanced ? 720 : 620)
    .onAppear { model.manageServices() }
    .sheet(
      isPresented: Binding(
        get: { model.report != nil || model.currentLogTaskID != nil },
        set: { if !$0 { closeDetails() } })
    ) {
      VStack(alignment: .leading) {
        if let report = model.report {
          Text("压缩包检查").font(.headline)
          ScrollView([.horizontal, .vertical]) {
            Text(report).font(.system(.body, design: .monospaced)).textSelection(.enabled)
          }
        } else if let task = model.tasks.first(where: { $0.id == model.currentLogTaskID }) {
          Text(task.title).font(.headline)
          Text(task.id.uuidString).textSelection(.enabled)
          Text(task.request.outputPath).textSelection(.enabled)
          List(model.selectedTaskLogs, id: \.timestamp) { entry in
            Text(entry.message).textSelection(.enabled)
          }
          Button("清除日志") { model.clearCurrentTaskLogs() }
        }
        Spacer()
        HStack {
          Spacer()
          Button("完成") { closeDetails() }.keyboardShortcut(.defaultAction)
        }
      }.padding().frame(width: 650, height: 460)
    }
  }
  private func closeDetails() {
    model.report = nil
    model.currentLogTaskID = nil
  }
  private var inputs: some View {
    VStack {
      HStack {
        Button("添加文件或文件夹…") { model.addInputItems() }.keyboardShortcut("o")
          .accessibilityLabel("选择文件或文件夹").accessibilityHint("添加输入文件或文件夹到列表")
        Button("选择压缩包…") { model.chooseSingleArchive() }
          .accessibilityLabel("选择压缩包文件").accessibilityHint("打开文件选择器以挑选已有的压缩包")
        Spacer()
        Button("清空") { model.clearInputs() }.disabled(model.selectedInputs.isEmpty)
          .accessibilityLabel("清空输入文件列表").accessibilityHint("移除所有已添加的输入文件和文件夹")
      }
      if model.selectedInputs.isEmpty {
        Button {
          model.addInputItems()
        } label: {
          VStack(spacing: 8) {
            Image(systemName: "tray.and.arrow.down").font(.largeTitle).foregroundColor(.accentColor)
            Text("拖入文件或文件夹，或点此选择").foregroundStyle(.secondary)
          }.frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
        }.buttonStyle(.plain)
      } else {
        ScrollView {
          LazyVStack {
            ForEach(model.selectedInputs, id: \.self) { path in
              HStack {
                Image(nsImage: NSWorkspace.shared.icon(forFile: path)).resizable().frame(
                  width: 18, height: 18)
                Text(URL(fileURLWithPath: path).lastPathComponent).lineLimit(1).help(path)
                Spacer()
                if let size = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.fileSizeKey]
                ).fileSize {
                  Text(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
                    .foregroundStyle(.secondary)
                }
                Button {
                  model.selectedInputs.removeAll { $0 == path }
                } label: {
                  Image(systemName: "xmark.circle")
                }
                .buttonStyle(.plain).accessibilityLabel("移除 " + path)
              }
            }
          }
        }
      }
    }.padding(12).frame(height: 152)
      .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
      .overlay(
        RoundedRectangle(cornerRadius: 10).stroke(
          hovering ? Color.accentColor : Color.secondary.opacity(0.25))
      )
      .onDrop(of: [UTType.fileURL.identifier], isTargeted: $hovering, perform: model.handleDrop)
  }
  private var compression: some View {
    HStack {
      Picker("格式", selection: $model.format) {
        Text("ZIP").tag(ArchiveFormat.zip)
        Text("7z").tag(ArchiveFormat.sevenZip)
      }.frame(width: 120)
      TextField(model.separate ? "使用各自文件名" : defaultName, text: $model.archiveName).disabled(
        model.separate)
      Text("." + model.format.rawValue)
      Toggle("分别压缩", isOn: $model.separate)
      Menu("预设") {
        ForEach(presets) { preset in
          Button(preset.id) {
            model.format = preset.format
            model.splitSizeText = preset.split
            model.sanitizeForWindows = preset.clean
            model.separate = preset.separate
          }
        }
        Button("管理预设…") { advanced = true }
      }.fixedSize()
    }
  }
  private var extraction: some View {
    HStack {
      Toggle("解压到同名文件夹", isOn: $model.folder)
      Spacer()
      if model.inspecting { ProgressView().controlSize(.small) }
      Group {
        Button("预览内容") { model.inspect(verify: false) }
        Button("完整性检测") { model.inspect(verify: true) }
      }.disabled(model.selectedInputs.count != 1 || model.inspecting)
    }
  }
  private var options: some View {
    VStack {
      HStack {
        SecureField("密码（可选）", text: $model.password)
        if compress {
          TextField("分卷大小（MB）", text: $model.splitSizeText)
          Toggle("Windows 兼容净化", isOn: $model.sanitizeForWindows)
        } else {
          Picker("同名文件", selection: $model.conflictPolicy) {
            Text("自动改名").tag(ConflictPolicy.rename)
            Text("跳过").tag(ConflictPolicy.skip)
            Text("覆盖").tag(ConflictPolicy.overwrite)
          }
        }
      }
      if compress {
        HStack {
          TextField("预设名称（不保存密码）", text: $name)
          Button("保存或更新") {
            let item = Preset(
              id: name, format: model.format, split: model.splitSizeText,
              clean: model.sanitizeForWindows, separate: model.separate)
            saved = (try? JSONEncoder().encode(presets.filter { $0.id != name } + [item])) ?? saved
            name = ""
          }.disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
          Menu("删除预设") {
            ForEach(presets) { item in
              Button(item.id) {
                saved = (try? JSONEncoder().encode(presets.filter { $0.id != item.id })) ?? saved
              }
            }
          }.fixedSize().disabled(presets.isEmpty)
        }
      }
    }.padding(.top, 6)
  }
}

struct SettingsPanelView: View {
  @EnvironmentObject var model: DesktopAppModel
  @State private var format = ArchiveFormat.zip
  @State private var split = ""
  @State private var output = ""
  @State private var clean = true
  @AppStorage("useSource") private var source = true
  @AppStorage("historyDays") private var days = 0
  @State private var feedback = ""
  var body: some View {
    VStack(alignment: .leading, spacing: 15) {
      Text("归档默认值").font(.headline)
      HStack {
        Picker("格式", selection: $format) {
          Text("ZIP").tag(ArchiveFormat.zip)
          Text("7z").tag(ArchiveFormat.sevenZip)
        }.fixedSize()
        TextField("分卷大小（MB）", text: $split)
        Toggle("Windows 兼容净化", isOn: $clean)
      }
      Toggle("默认保存到源文件所在目录", isOn: $source)
      HStack {
        TextField("默认输出目录", text: $output)
        Button("浏览…") {
          let panel = NSOpenPanel()
          panel.canChooseDirectories = true
          panel.canChooseFiles = false
          if panel.runModal() == .OK, let path = panel.url?.path { output = path }
        }
      }.disabled(source)
      Picker("成功记录保留期限", selection: $days) {
        Text("永久").tag(0)
        ForEach([7, 30, 90], id: \.self) { Text("\($0) 天") }
      }
      HStack {
        Button("保存设置") {
          guard split.isEmpty || (Int(split) ?? 0) > 0, !output.isEmpty else {
            feedback = "请检查分卷大小和输出路径"
            return
          }
          model.errorMessage = nil
          model.updateSettings(
            format: format, splitSize: Int(split), outputPath: output, sanitize: clean)
          feedback = model.errorMessage ?? "已保存"
        }.buttonStyle(.borderedProminent)
        Text(feedback)
      }
      Divider()
      Text("Finder 快速操作").font(.headline)
      Text("压缩为 ZIP、压缩为 7z、解压到当前目录").foregroundStyle(.secondary)
      Text(model.quickActionInstallMessage ?? "正在检查…")
      HStack {
        Button("安装或修复") { model.manageServices("install") }
          .accessibilityLabel("安装 Finder 快速操作").accessibilityHint("安装或更新三个快捷命令")
        Button("检查") { model.manageServices() }
        Button("移除") { model.manageServices("remove") }
        Spacer()
        Button("打开系统设置") {
          NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/System Settings.app"))
        }
      }
      Text("如未显示，请在系统设置中搜索「扩展」，启用 Finder 快速操作。").font(.caption).foregroundStyle(.secondary)
    }.padding(24).frame(width: 535)
      .onAppear {
        format = model.settings.defaultFormat
        split = model.settings.defaultSplitSizeMB.map(String.init) ?? ""
        output = model.settings.defaultOutputPath
        clean = model.settings.sanitizeForWindows
        model.manageServices()
      }
  }
}
