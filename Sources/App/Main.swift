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
  private var sessionInactive = false
  private var asleep = false
  private var closing = false
  private var readyToTerminate = false

  static func main() {
    if CommandLine.arguments.contains("--self-test") {
      Self.check()
      return
    }
    if CommandLine.arguments.contains("--diagnose") {
      print("issue:", DeviceIssue.scan().map { "\($0)" } ?? "none")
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
        MenuApp.delegate.model.diagnose(DeviceIssue.scan())
        MenuApp.delegate.updateIcon()
      }
    }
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
    let symbol = model.running ? "mic.fill" : "pause.circle"
    item.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Vibe Mic 3")
    item.button?.toolTip = "Vibe Mic 3\n" + model.receiver + "\n" + model.power
  }

  func menuWillOpen(_ menu: NSMenu) {
    model.menuVisible(true)
    menu.removeAllItems()
    func row(_ title: String, _ action: Selector? = nil, key: String = "") {
      menu.addItem(withTitle: title, action: action, keyEquivalent: key).target = self
    }
    let lang = model.language
    row("Vibe Mic 3")
    row(lang.text("USB 接收器", "USB receiver") + "    " + model.receiver)
    row(lang.text("电源键", "Power button") + "    " + model.power)
    if let telemetry = model.telemetry {
      for tx in telemetry.transmitters {
        row(lang.text("发射器电量", "Transmitter battery") + "    " + tx.battery.text(lang))
      }
      row(lang.text("接收器电量", "Receiver battery") + "    " + telemetry.receiver.text(lang))
    }
    menu.addItem(.separator())
    for action in TapAction.allCases {
      let key =
        model.bindings.enabled(action)
        ? model.bindings[action].keycaps(in: lang).joined() : lang.text("已关闭", "Off")
      row(action.title(lang) + "    " + key)
    }
    menu.addItem(.separator())
    row(lang.text("按键设置…", "Shortcuts…"), #selector(show), key: ",")
    if !preview {
      row(lang.text("检查更新…", "Check for Updates…"), #selector(checkForUpdates))
    }
    let picker = NSMenu()
    for language in AppLanguage.allCases {
      let choice = picker.addItem(
        withTitle: language.text("中文", "English"),
        action: #selector(changeLanguage(_:)), keyEquivalent: "")
      choice.target = self
      choice.representedObject = language.rawValue
      choice.state = language == lang ? .on : .off
    }
    let languageItem = menu.addItem(
      withTitle: lang.text("语言", "Language"), action: nil, keyEquivalent: "")
    languageItem.submenu = picker
    if !model.conflict && !preview {
      row(
        model.running ? lang.text("暂停监听", "Pause") : lang.text("开始监听", "Start listening"),
        #selector(toggle))
    }
    if !preview {
      menu.addItem(.separator())
      let login = LoginItem.status
      row(LoginItem.title(lang), #selector(toggleLoginItem))
      menu.items.last?.state =
        login == .enabled ? .on : login == .requiresApproval ? .mixed : .off
      row(
        lang.text("启动后自动开始监听", "Start Listening on Launch"),
        #selector(toggleListensOnLaunch))
      menu.items.last?.state = model.listensOnLaunch ? .on : .off
      row(
        lang.text("接入接收器时设为系统麦克风", "Use Receiver as Mic When Connected"),
        #selector(toggleSelectsMic))
      menu.items.last?.state = model.selectsMic ? .on : .off
      menu.addItem(.separator())
    }
    row(lang.text("退出 Vibe Mic 3", "Quit Vibe Mic 3"), #selector(quit), key: "q")
  }

  @objc private func changeLanguage(_ item: NSMenuItem) {
    guard let raw = item.representedObject as? String, let lang = AppLanguage(rawValue: raw) else {
      return
    }
    model.setLanguage(lang)
  }

  func menuDidClose(_ menu: NSMenu) { model.menuVisible(false) }
  @objc private func toggle() {
    model.toggle()
    updateIcon()
  }
  @objc private func toggleListensOnLaunch() {
    model.setListensOnLaunch(!model.listensOnLaunch)
  }
  @objc private func toggleSelectsMic() { model.setSelectsMic(!model.selectsMic) }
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
    let appMenu = NSMenu(title: "Vibe Mic 3")
    appMenu.addItem(
      withTitle: lang.text("关于 Vibe Mic 3", "About Vibe Mic 3"),
      action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
    if !preview {
      let updateItem = appMenu.addItem(
        withTitle: lang.text("检查更新…", "Check for Updates…"),
        action: #selector(checkForUpdates), keyEquivalent: "")
      updateItem.target = self
    }
    appMenu.addItem(.separator())
    appMenu.addItem(
      withTitle: lang.text("隐藏 Vibe Mic 3", "Hide Vibe Mic 3"),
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
      withTitle: lang.text("退出 Vibe Mic 3", "Quit Vibe Mic 3"),
      action: #selector(quit), keyEquivalent: "q")
    quitItem.target = self
    appRoot.submenu = appMenu
    bar.addItem(appRoot)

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

  static func makeWindow(model: AppModel) -> NSWindow {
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
    pane.backgroundColor = .black
    pane.isReleasedWhenClosed = false
    let host = NSHostingView(rootView: SettingsView(model: model))
    host.safeAreaRegions = []
    host.sizingOptions = []
    host.frame = rect
    pane.contentView = host
    pane.setContentSize(Studio.size)
    return pane
  }

  @objc private func show() {
    if window == nil {
      let pane = Self.makeWindow(model: model)
      pane.delegate = self
      pane.center()
      window = pane
    }
    let switched = NSApp.activationPolicy() != .regular
    if switched { NSApp.setActivationPolicy(.regular) }
    NSApp.activate(ignoringOtherApps: true)
    window?.makeKeyAndOrderFront(nil)
    if switched {
      DispatchQueue.main.async { [weak self] in
        NSApp.activate(ignoringOtherApps: true)
        self?.window?.makeKeyAndOrderFront(nil)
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
      ? language.text("Vibe Mic 3 离线预览", "Vibe Mic 3 Offline Preview")
      : language.text("Vibe Mic 3 按键设置", "Vibe Mic 3 Shortcuts")
  }
}
