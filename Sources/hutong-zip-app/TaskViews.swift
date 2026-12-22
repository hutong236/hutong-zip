import AppKit
import Combine
import HutongZipCore
import SwiftUI

extension ArchiveTaskRecord: Identifiable {
  var active: Bool { state == .pending || state == .running }
  var title: String {
    if operation == .compress { return request.resultURL.lastPathComponent }
    return URL(fileURLWithPath: request.inputPaths.first ?? "").lastPathComponent
  }
  var ratio: String? {
    guard let summary = commandSummary,
      let marker = summary.range(of: "\n压缩后占比 ", options: .backwards)
    else { return nil }
    return String(summary[marker.lowerBound...]).trimmingCharacters(in: .newlines)
  }
  var status: String {
    switch state {
    case .pending: "排队中"
    case .running: progress > 0 ? "\(Int(progress * 100))%" : "处理中"
    case .success: "已完成"
    case .failed: "失败"
    case .canceled: "已取消"
    }
  }
  var needsPassword: Bool { error?.code == .wrongPassword || commandSummary == "password-required" }
  @MainActor func reveal() {
    let target = request.resultURL
    if operation == .compress && FileManager.default.fileExists(atPath: target.path) {
      NSWorkspace.shared.activateFileViewerSelecting([target])
    } else {
      NSWorkspace.shared.open(URL(fileURLWithPath: request.outputPath))
    }
  }
}

struct TaskRow: View {
  @EnvironmentObject var model: DesktopAppModel
  let task: ArchiveTaskRecord
  var compact = false
  var dismiss: () -> Void = {}
  var body: some View {
    HStack(spacing: 10) {
      Image(systemName: task.operation == .compress ? "archivebox" : "folder")
        .font(.title2).foregroundStyle(Color.accentColor)
      VStack(alignment: .leading, spacing: 4) {
        HStack {
          Text(task.title).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
          Spacer()
          Text(model.paused.contains(task.id) ? "已暂停" : task.status).foregroundColor(
            task.state == .failed ? .red : task.state == .success ? .green : .secondary)
        }
        if task.active {
          if let estimate = model.estimates[task.id] {
            Text(estimate).font(.caption).foregroundStyle(.secondary).lineLimit(1)
          }
          if task.progress > 0 {
            ProgressView(value: task.progress)
          } else {
            ProgressView().progressViewStyle(.linear)
          }
        } else if let error = task.error {
          Text(error.message).font(.caption).foregroundColor(.red).lineLimit(2)
        } else if !compact {
          HStack {
            Text(task.operation == .compress ? "压缩" : "解压")
            Text(task.updatedAt, style: .date)
            Text(task.updatedAt, style: .time)
            if let ratio = task.ratio { Text(ratio) }
          }.foregroundStyle(.secondary).font(.caption)
        }
      }
      if task.active {
        if model.owned.contains(task.id) {
          if task.state == .running {
            Button(model.paused.contains(task.id) ? "继续" : "暂停") { model.togglePause(task.id) }
          }
          Button("取消") { model.cancel(taskID: task.id) }
        }
      } else if task.state == .success {
        Button {
          task.reveal()
        } label: {
          Image(systemName: "magnifyingglass")
        }
        .help("在 Finder 中显示").accessibilityLabel("在 Finder 中显示")
      } else {
        Button(task.needsPassword ? "输入密码" : "重试") {
          if task.needsPassword {
            model.retryWithPassword(task)
          } else {
            model.retry(taskID: task.id)
          }
          dismiss()
        }
      }
      if !compact {
        Menu {
          Button("详情与日志") { model.loadLogs(taskID: task.id) }
          if !task.active { Button("移除记录") { model.clearTask(taskID: task.id) } }
        } label: {
          Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.borderlessButton).fixedSize().accessibilityLabel("任务操作")
      }
    }.padding(.vertical, 5).help(task.request.outputPath)
  }
}

struct HistoryView: View {
  @EnvironmentObject var model: DesktopAppModel
  @State private var filter = "全部"
  @State private var query = ""
  var filtered: [ArchiveTaskRecord] {
    model.tasks.filter { task in
      (query.isEmpty || task.title.localizedCaseInsensitiveContains(query))
        && (filter == "全部" || filter == "进行中" && task.active
          || filter == "已完成" && task.state == .success || filter == "异常" && task.state == .failed)
    }
  }
  var body: some View {
    VStack {
      HStack {
        Text("任务").font(.headline)
        Picker("任务状态", selection: $filter) {
          ForEach(["全部", "进行中", "已完成", "异常"], id: \.self) { Text($0) }
        }.pickerStyle(.segmented).labelsHidden().frame(maxWidth: 290)
        Spacer()
        TextField("搜索文件名", text: $query).frame(maxWidth: 150)
        Button("清除已完成") { model.clearCompleted() }
          .disabled(!model.tasks.contains { $0.state == .success })
      }
      if filtered.isEmpty {
        Text("暂无匹配任务").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        List(filtered) { task in
          TaskRow(task: task).contentShape(Rectangle()).onTapGesture(count: 2) {
            if task.state == .success { task.reveal() } else { model.loadLogs(taskID: task.id) }
          }
        }.listStyle(.plain)
      }
    }.frame(minHeight: 140)
  }
}

@MainActor
final class ProgressHUDController: ObservableObject {
  @Published var rows = [ArchiveTaskRecord]()
  private let panel = NSPanel(
    contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered,
    defer: false)
  private var observation: AnyCancellable?
  private var hidden = Set<UUID>()
  private let since = Date().addingTimeInterval(-1)
  init(model: DesktopAppModel) {
    panel.isReleasedWhenClosed = false
    panel.level = .floating
    panel.hidesOnDeactivate = false
    panel.isMovableByWindowBackground = true
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.contentView = NSHostingView(
      rootView: FloatingTasks(controller: self).environmentObject(model))
    observation = model.$tasks.sink { [weak self] tasks in self?.update(tasks) }
  }
  func hide(_ ids: [UUID]) {
    hidden.formUnion(ids)
    rows.removeAll { hidden.contains($0.id) }
    if rows.isEmpty { panel.orderOut(nil) }
  }
  func update(_ tasks: [ArchiveTaskRecord]) {
    rows = tasks.filter {
      !hidden.contains($0.id) && $0.createdAt >= since
        && ($0.active || $0.state == .failed || $0.updatedAt.timeIntervalSinceNow > -2)
    }
    guard !rows.isEmpty else {
      panel.orderOut(nil)
      return
    }
    let height = CGFloat(min(4, rows.count)) * 76 + 50
    if !panel.isVisible, let screen = NSScreen.main?.visibleFrame {
      panel.setFrame(
        NSRect(x: screen.maxX - 428, y: screen.maxY - height - 24, width: 408, height: height),
        display: true)
      panel.orderFrontRegardless()
    } else if panel.frame.height != height {
      panel.setFrame(
        NSRect(x: panel.frame.minX, y: panel.frame.maxY - height, width: 408, height: height),
        display: true)
    }
  }
}

private struct FloatingTasks: View {
  @ObservedObject var controller: ProgressHUDController
  var body: some View {
    VStack {
      HStack {
        Text("Hutong Zip · \(controller.rows.count) 项任务").font(.headline)
        Spacer()
        Button("收起") { controller.hide(controller.rows.map(\.id)) }.buttonStyle(.plain)
      }
      ScrollView {
        ForEach(controller.rows) { task in
          TaskRow(task: task, compact: true) { controller.hide([task.id]) }.frame(height: 64)
        }
      }
    }.padding(14).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
  }
}

@MainActor
final class MenuBarController: NSObject, NSMenuDelegate {
  let model: DesktopAppModel
  private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
  private var observation: AnyCancellable?
  init(model: DesktopAppModel) {
    self.model = model
    super.init()
    let menu = NSMenu()
    menu.delegate = self
    item.menu = menu
    item.button?.image = NSImage(
      systemSymbolName: "archivebox", accessibilityDescription: "Hutong Zip")
    observation = model.$tasks.sink { [weak self] tasks in
      let active = tasks.filter(\.active)
      self?.item.button?.title =
        active.isEmpty ? "" : " " + (active.count == 1 ? active[0].status : "\(active.count) 项")
    }
  }
  func menuWillOpen(_ menu: NSMenu) {
    menu.removeAllItems()
    func add(_ title: String, _ action: Selector) -> NSMenuItem {
      let entry = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
      entry.target = self
      return entry
    }
    _ = add("快速压缩为 ZIP…", #selector(zip))
    _ = add("快速压缩为 7z…", #selector(seven))
    _ = add("快速解压…", #selector(extract))
    menu.addItem(.separator())
    menu.addItem(withTitle: "最近任务", action: nil, keyEquivalent: "")
    for task in model.tasks.prefix(6) {
      let entry = add(String(task.title.prefix(34)) + "  ·  " + task.status, #selector(detail(_:)))
      entry.representedObject = task.id
    }
    menu.addItem(.separator())
    _ = add("打开主窗口", #selector(open))
    _ = add("设置…", #selector(settings))
    _ = add("退出 Hutong Zip", #selector(quit))
  }
  @objc func zip() { model.runQuickMenuAction(.quickCompressZip) }
  @objc func seven() { model.runQuickMenuAction(.quickCompress7z) }
  @objc func extract() { model.runQuickMenuAction(.quickExtract) }
  @objc func open() { model.showMain() }
  @objc func settings() { model.showSettings() }
  @objc func quit() { NSApp.terminate(nil) }
  @objc func detail(_ item: NSMenuItem) {
    model.showMain()
    if let id = item.representedObject as? UUID { model.loadLogs(taskID: id) }
  }
}
