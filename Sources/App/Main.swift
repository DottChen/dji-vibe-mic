import AppKit
import RemoteCore
import SwiftUI

@main
final class MenuApp: NSObject, NSApplicationDelegate, NSMenuDelegate {
  static let delegate = MenuApp()
  private let instance = Instance()
  private let preview = CommandLine.arguments.contains("--preview")
  private lazy var model = AppModel(preview: preview)
  private lazy var item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
  private var window: NSWindow?
  private var sessionInactive = false
  private var asleep = false
  private var closing = false

  static func main() {
    if CommandLine.arguments.contains("--self-test") {
      Self.check()
      return
    }
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    app.delegate = delegate
    app.run()
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    guard preview || instance.acquire() else {
      instance.activateOwner()
      NSApp.terminate(nil)
      return
    }
    let menu = NSMenu()
    menu.delegate = self
    item.menu = menu
    updateIcon()
    show()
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
        MenuApp.delegate.updateIcon()
      }
    }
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
    row("Vibe Mic 3")
    row("USB 接收器    " + model.receiver)
    row("电源键    " + model.power)
    menu.addItem(.separator())
    for (title, action) in zip(["配对键单击", "电源键单击", "电源键双击"], TapAction.allCases) {
      let key = model.bindings.enabled(action) ? model.bindings[action].keycaps.joined() : "已关闭"
      row(title + "    " + key)
    }
    menu.addItem(.separator())
    row("按键设置…", #selector(show), key: ",")
    if !model.conflict && !preview {
      row(model.running ? "暂停监听" : "开始监听", #selector(toggle))
    }
    row("退出 Vibe Mic 3", #selector(quit), key: "q")
  }

  func menuDidClose(_ menu: NSMenu) { model.menuVisible(false) }
  @objc private func toggle() {
    model.toggle()
    updateIcon()
  }
  @objc private func quit() { NSApp.terminate(nil) }

  @objc private func show() {
    if window == nil {
      let host = NSHostingController(rootView: SettingsView(model: model))
      let pane = NSWindow(contentViewController: host)
      pane.styleMask = [.titled, .closable, .miniaturizable]
      pane.title = preview ? "Vibe Mic 3 离线预览" : "按键设置"
      pane.isReleasedWhenClosed = false
      pane.center()
      window = pane
    }
    NSApp.activate(ignoringOtherApps: true)
    window?.makeKeyAndOrderFront(nil)
  }

  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool
  {
    show()
    return true
  }

  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    if closing { return .terminateLater }
    closing = true
    model.shutdown { NSApp.reply(toApplicationShouldTerminate: true) }
    return .terminateLater
  }
}
