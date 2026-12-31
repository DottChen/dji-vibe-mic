import AppKit
import Combine
import RemoteCore
import SwiftUI

@main
final class MenuApp: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
  static let delegate = MenuApp()
  private let instance = Instance()
  private let preview = CommandLine.arguments.contains("--preview")
  private lazy var model = AppModel(preview: preview)
  private let updater = Updater()
  private lazy var item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
  private var window: NSWindow?
  private var languageObserver: AnyCancellable?
  private var journalObserver: AnyCancellable?
  private var sessionInactive = false
  private var asleep = false
  private var closing = false
  private var readyToTerminate = false

  static func main() {
    if CommandLine.arguments.contains("--self-test") {
      Self.check()
      return
    }
    if CommandLine.arguments.contains("--test-daily-pipeline") {
      Self.checkDailyPipelineEndToEnd()
      return
    }
    if CommandLine.arguments.contains("--test-local-diarizer") {
      Self.checkLocalDiarizerEndToEnd()
      return
    }
    if CommandLine.arguments.contains("--diagnose") {
      let health = DeviceIssue.inspect()
      print("issue:", health.issue.map { "\($0)" } ?? "none")
      print("model:", health.detectedModel?.title ?? "unknown")
      print("usb:", health.usbIDHex)
      let mic = MicInput.receiver()
      print("microphone:", mic == nil ? "not found" : "found")
      print("default input:", mic != nil && mic == MicInput.currentInput() ? "receiver" : "other")
      return
    }
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    app.delegate = delegate
    app.run()
  }

  /// Only valid while the launch Apple event is being handled.
  private static var launchedAtLogin: Bool {
    guard let event = NSAppleEventManager.shared().currentAppleEvent else { return false }
    return event.eventID == kAEOpenApplication
      && event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    let atLogin = Self.launchedAtLogin
    guard preview || instance.acquire() else {
      instance.activateOwner()
      NSApp.terminate(nil)
      return
    }
    let menu = NSMenu()
    menu.delegate = self
    item.menu = menu
    rebuildMainMenu()
    languageObserver = model.$language.removeDuplicates().sink { [weak self] _ in
      DispatchQueue.main.async { [weak self] in
        guard let self else { return }
        self.window?.title = self.model.windowTitle
        self.rebuildMainMenu()
        self.updateIcon()
      }
    }
    journalObserver = model.dailyJournal.$isCapturing.removeDuplicates().sink { [weak self] _ in
      DispatchQueue.main.async { [weak self] in self?.updateIcon() }
    }
    updateIcon()
    if !atLogin { show() }
    guard !preview else { return }
    let center = NSWorkspace.shared.notificationCenter
    for event in [
      NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification,
      NSWorkspace.sessionDidResignActiveNotification,
      NSWorkspace.sessionDidBecomeActiveNotification,
      NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
    ] {
      center.addObserver(self, selector: #selector(workspaceChanged), name: event, object: nil)
    }
    Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
      MainActor.assumeIsolated {
        MenuApp.delegate.model.refresh()
        MenuApp.delegate.model.updateInterfaceHealth(DeviceIssue.inspect())
        MenuApp.delegate.updateIcon()
      }
    }
    model.updateInterfaceHealth(DeviceIssue.inspect())
    model.startOnLaunch()
    updateIcon()
  }

  @objc private func workspaceChanged(_ note: Notification) {
    switch note.name {
    case NSWorkspace.willSleepNotification: asleep = true
    case NSWorkspace.didWakeNotification: asleep = false
    case NSWorkspace.sessionDidResignActiveNotification: sessionInactive = true
    case NSWorkspace.sessionDidBecomeActiveNotification: sessionInactive = false
    default:
      model.refresh()
      return
    }
    model.suspend(asleep || sessionInactive)
  }

  private func updateIcon() {
    let symbol: String
    if model.issue != nil {
      symbol = "exclamationmark.triangle.fill"
    } else if model.dailyJournal.isCapturing {
      symbol = "record.circle.fill"
    } else if model.running {
      symbol = "mic.fill"
    } else {
      symbol = "pause.circle"
    }
    item.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "VibeMic")
    let recLine: String = {
      if model.dailyJournal.isCapturingMic && model.dailyJournal.isCapturingSystemAudio {
        return "\n" + model.language.text("每日录音中（麦克风 + 电脑音频）", "Daily recording (Mic + System Audio)")
      }
      if model.dailyJournal.isCapturingSystemAudio {
        return "\n" + model.language.text("每日录音中（电脑音频）", "Daily recording (System Audio)")
      }
      if model.dailyJournal.isCapturing {
        return "\n" + model.language.text("每日录音中", "Daily recording active")
      }
      return ""
    }()
    item.button?.toolTip = "VibeMic\n" + model.receiver + "\n" + model.power + recLine
  }

  /// Pure native macOS NSMenu matching PRD-06 (two-line read-only summary + quick actions + native checkmarks).
  func menuWillOpen(_ menu: NSMenu) {
    model.menuVisible(true)
    menu.removeAllItems()

    let lang = model.language

    func infoRow(_ title: String) {
      let mi = menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
      mi.isEnabled = false
    }
    func actionRow(
      _ title: String, _ action: Selector, key: String = "",
      state: NSControl.StateValue = .off
    ) {
      let mi = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
      mi.target = self
      mi.state = state
    }

    // Header Line 1: App + listening + recording state
    var headerParts = ["VibeMic"]
    if model.running {
      headerParts.append(lang.text("监听中", "Listening"))
    } else {
      headerParts.append(lang.text("已暂停", "Paused"))
    }
    if model.dailyJournal.isCapturing {
      headerParts.append(lang.text("录音中", "Recording"))
    }
    if model.dailyJournal.pipelinePhase != .idle {
      headerParts.append(model.dailyJournal.pipelinePhase.badgeTitle(lang))
    }
    infoRow(headerParts.joined(separator: " · "))

    // Header Line 2: RX/TX battery or fault/model summary
    if let issue = model.issue {
      infoRow(issue.title(lang))
    } else if let telemetry = model.telemetry {
      var parts = ["RX " + telemetry.receiver.text(lang)]
      if let tx = telemetry.transmitters.min(by: { ($0.battery.bars ?? 7) < ($1.battery.bars ?? 7) })
      {
        parts.append("TX " + tx.battery.text(lang))
      }
      infoRow(parts.joined(separator: "  ·  "))
    } else if let detected = model.detectedModel {
      infoRow(detected.title)
    } else {
      infoRow(lang.text("未连接接收器", "No receiver connected"))
    }

    menu.addItem(.separator())

    // Primary Window & Daily Journal Quick Actions
    actionRow(lang.text("打开 VibeMic…", "Open VibeMic…"), #selector(openMainWindow), key: ",")
    if !preview {
      actionRow(lang.text("打开今日 Markdown", "Open Today's Markdown"), #selector(openTodayMarkdown))
      actionRow(lang.text("立即生成总结", "Summarize Today Now"), #selector(summarizeToday))
      actionRow(lang.text("扫描发射器内录", "Scan Transmitter Audio"), #selector(scanInternalAudio))
    }

    menu.addItem(.separator())

    // Toggles with native macOS checkmarks
    if !model.conflict && !preview {
      actionRow(
        model.running
          ? lang.text("暂停按键监听", "Pause Button Listening")
          : lang.text("开始按键监听", "Start Button Listening"),
        #selector(toggle))
    }
    if !preview {
      actionRow(
        lang.text("自动每日录音", "Auto Daily Recording"),
        #selector(toggleDailyRecording),
        state: model.dailyJournal.config.enabled ? .on : .off)
      actionRow(
        lang.text("同时录制电脑音频", "Record System Audio"),
        #selector(toggleSystemAudioRecording),
        state: model.dailyJournal.config.captureSystemAudio ? .on : .off)
      actionRow(
        lang.text("发射器连上自动切麦", "Auto-Switch Mic on TX Connect"),
        #selector(toggleSelectsMic),
        state: model.selectsMic ? .on : .off)
      let login = LoginItem.status
      actionRow(
        LoginItem.title(lang),
        #selector(toggleLoginItem),
        state: login == .enabled ? .on : login == .requiresApproval ? .mixed : .off)
    }

    menu.addItem(.separator())

    if !preview {
      actionRow(lang.text("检查更新…", "Check for Updates…"), #selector(checkForUpdates))
    }
    actionRow(lang.text("退出 VibeMic", "Quit VibeMic"), #selector(quit), key: "q")
  }

  func menuDidClose(_ menu: NSMenu) { model.menuVisible(false) }

  @objc private func openMainWindow() {
    if model.issue != nil {
      model.selectedTab = .device
    }
    show()
  }

  @objc private func toggle() {
    model.toggle()
    updateIcon()
  }
  @objc private func toggleSelectsMic() { model.setSelectsMic(!model.selectsMic) }
  @objc private func toggleDailyRecording() {
    model.dailyJournal.setEnabled(!model.dailyJournal.config.enabled)
    updateIcon()
  }
  @objc private func toggleSystemAudioRecording() {
    model.dailyJournal.setCaptureSystemAudio(!model.dailyJournal.config.captureSystemAudio)
    updateIcon()
  }
  @objc private func openTodayMarkdown() { model.dailyJournal.openTodayMarkdown() }
  @objc private func summarizeToday() { model.dailyJournal.summarizeToday(forceRetranscribe: false) }
  @objc private func scanInternalAudio() { model.dailyJournal.scanMountedTransmitter(manual: true) }
  @objc private func toggleLoginItem() { LoginItem.toggle(model.language) }
  @objc private func checkForUpdates() {
    updater.check(model: model) { [weak self] done in
      guard let self else { return }
      self.closing = true
      self.model.shutdown {
        self.readyToTerminate = true
        done()
      }
    }
  }
  @objc private func quit() { NSApp.terminate(nil) }

  private func rebuildMainMenu() {
    let lang = model.language
    let bar = NSMenu()

    let appRoot = NSMenuItem()
    let appMenu = NSMenu(title: "VibeMic")
    appMenu.addItem(
      withTitle: lang.text("关于 VibeMic", "About VibeMic"),
      action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
    if !preview {
      let updateItem = appMenu.addItem(
        withTitle: lang.text("检查更新…", "Check for Updates…"),
        action: #selector(checkForUpdates), keyEquivalent: "")
      updateItem.target = self
    }
    appMenu.addItem(.separator())
    appMenu.addItem(
      withTitle: lang.text("隐藏 VibeMic", "Hide VibeMic"),
      action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
    let hideOthers = appMenu.addItem(
      withTitle: lang.text("隐藏其他", "Hide Others"),
      action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
    hideOthers.keyEquivalentModifierMask = [.command, .option]
    appMenu.addItem(
      withTitle: lang.text("全部显示", "Show All"),
      action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
    appMenu.addItem(.separator())
    let quitItem = appMenu.addItem(
      withTitle: lang.text("退出 VibeMic", "Quit VibeMic"),
      action: #selector(quit), keyEquivalent: "q")
    quitItem.target = self
    appRoot.submenu = appMenu
    bar.addItem(appRoot)

    let editRoot = NSMenuItem()
    let editMenu = NSMenu(title: lang.text("编辑", "Edit"))
    editMenu.addItem(
      withTitle: lang.text("撤销", "Undo"),
      action: Selector(("undo:")), keyEquivalent: "z")
    let redoItem = editMenu.addItem(
      withTitle: lang.text("重做", "Redo"),
      action: Selector(("redo:")), keyEquivalent: "z")
    redoItem.keyEquivalentModifierMask = [.command, .shift]
    editMenu.addItem(.separator())
    editMenu.addItem(
      withTitle: lang.text("剪切", "Cut"),
      action: #selector(NSText.cut(_:)), keyEquivalent: "x")
    editMenu.addItem(
      withTitle: lang.text("复制", "Copy"),
      action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    editMenu.addItem(
      withTitle: lang.text("粘贴", "Paste"),
      action: #selector(NSText.paste(_:)), keyEquivalent: "v")
    editMenu.addItem(
      withTitle: lang.text("删除", "Delete"),
      action: #selector(NSText.delete(_:)), keyEquivalent: "")
    editMenu.addItem(
      withTitle: lang.text("全选", "Select All"),
      action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
    editRoot.submenu = editMenu
    bar.addItem(editRoot)

    let viewRoot = NSMenuItem()
    let viewMenu = NSMenu(title: lang.text("前往", "Go"))
    for (idx, tab) in SidebarTab.allCases.enumerated() {
      let mi = viewMenu.addItem(
        withTitle: tab.title(lang),
        action: #selector(selectTabFromMenu(_:)),
        keyEquivalent: "\(idx + 1)")
      mi.target = self
      mi.representedObject = tab.rawValue
    }
    viewRoot.submenu = viewMenu
    bar.addItem(viewRoot)

    let windowRoot = NSMenuItem()
    let windowMenu = NSMenu(title: lang.text("窗口", "Window"))
    windowMenu.addItem(
      withTitle: lang.text("关闭", "Close"),
      action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
    windowMenu.addItem(
      withTitle: lang.text("最小化", "Minimize"),
      action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
    windowRoot.submenu = windowMenu
    bar.addItem(windowRoot)

    NSApp.mainMenu = bar
    NSApp.windowsMenu = windowMenu
  }

  @objc private func selectTabFromMenu(_ item: NSMenuItem) {
    guard let raw = item.representedObject as? String, let tab = SidebarTab(rawValue: raw) else {
      return
    }
    model.selectedTab = tab
    show()
  }

  static func makeWindow(model: AppModel, onCheckForUpdates: @escaping () -> Void = {}) -> NSWindow
  {
    let rect = NSRect(origin: .zero, size: Studio.size)
    let pane = NSWindow(
      contentRect: rect,
      styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
      backing: .buffered, defer: false)
    pane.title = model.windowTitle
    pane.titleVisibility = .hidden
    pane.titlebarAppearsTransparent = true
    pane.titlebarSeparatorStyle = .none
    pane.appearance = NSAppearance(named: .darkAqua)
    pane.backgroundColor = NSColor(red: 0.102, green: 0.106, blue: 0.122, alpha: 1)
    pane.isReleasedWhenClosed = false
    let host = NSHostingView(
      rootView: SettingsView(model: model, onCheckForUpdates: onCheckForUpdates))
    host.safeAreaRegions = []
    host.sizingOptions = []
    host.frame = rect
    pane.contentView = host
    pane.setContentSize(Studio.size)
    return pane
  }

  @objc private func show() {
    if window == nil {
      let pane = Self.makeWindow(model: model) { [weak self] in self?.checkForUpdates() }
      pane.delegate = self
      pane.center()
      window = pane
    }
    presentWindow(window)
  }

  private func presentWindow(_ target: NSWindow?) {
    guard let target else { return }
    let switched = NSApp.activationPolicy() != .regular
    if switched { NSApp.setActivationPolicy(.regular) }
    NSApp.activate(ignoringOtherApps: true)
    target.makeKeyAndOrderFront(nil)
    if switched {
      DispatchQueue.main.async {
        NSApp.activate(ignoringOtherApps: true)
        target.makeKeyAndOrderFront(nil)
      }
    }
  }

  func windowWillClose(_ notification: Notification) {
    guard !closing, !updater.isBusy else { return }
    NSApp.setActivationPolicy(.accessory)
  }

  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool
  {
    show()
    return true
  }

  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    if readyToTerminate { return .terminateNow }
    if closing { return .terminateLater }
    closing = true
    model.shutdown {
      self.readyToTerminate = true
      NSApp.reply(toApplicationShouldTerminate: true)
    }
    return .terminateLater
  }
}

extension AppModel {
  var windowTitle: String {
    preview
      ? language.text("VibeMic 离线预览", "VibeMic Offline Preview")
      : "VibeMic"
  }
}
