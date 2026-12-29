import AppKit
import Combine
import IOKit.hid
import RemoteCore

nonisolated func uptimeMS() -> Int { Int(ProcessInfo.processInfo.systemUptime * 1000) }

/// A preview never touches permissions, user bindings, USB or keyboard output.
final class AppModel: ObservableObject {
  @Published private(set) var bindings: Bindings
  @Published private(set) var running = false
  @Published private(set) var recording = false
  @Published private(set) var conflict = false
  @Published private(set) var trusted = false
  @Published private(set) var monitored = false
  @Published private(set) var receiver = "未开始监听"
  @Published private(set) var power = "未开始监听"
  @Published private(set) var lastEvent = "点击快捷键即可修改"
  let preview: Bool
  private var sleeping = false
  private var shuttingDown = false
  private var inMenu = false
  private var pending: (TapAction, Focus)?
  private var nextSend = 0
  private let loop = PowerLoop()
  private lazy var hid = Receiver(
    status: { [weak self] in self?.receiver = $0 },
    tap: { [weak self] in self?.pair() })
  static let previousIDs: Set<String> = [
    "local.dji-vibe-mic", "local.dji-vibe-mic.power", "local.dji-vibe-mic.preview",
  ]

  init(preview: Bool = false) {
    self.preview = preview
    bindings = preview ? Bindings() : .load(from: .standard)
    if preview {
      receiver = "离线预览"
      power = "不会向设备发送指令"
    } else {
      refresh()
    }
  }

  var needsHID: Bool { bindings.enabled(.dictate) }
  var anyPower: Bool { bindings.enabled(.send) || bindings.enabled(.undo) }
  var permitted: Bool { trusted && (!needsHID || monitored) }
  private var active: Bool {
    running && !preview && !shuttingDown && !sleeping && !conflict && !recording && permitted
  }

  static var legacyRunning: Bool {
    previousIDs.contains { id in
      NSRunningApplication.runningApplications(withBundleIdentifier: id).contains { !$0.isTerminated }
    }
  }

  func refresh() {
    guard !preview, !shuttingDown else { return }
    let busy = Self.legacyRunning
    if busy {
      if !conflict || running {
        conflict = true
        running = false
        reconnect()
      }
      return
    }
    let access = Focus.allowed
    let monitor = IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted
    guard busy != conflict || access != trusted || monitor != monitored else { return }
    conflict = busy
    trusted = access
    monitored = monitor
    if busy || !permitted { running = false }
    reconnect()
  }

  func requestAccess() {
    refresh()
    guard !preview, !conflict, !shuttingDown else { return }
    if needsHID && !monitored {
      if IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeUnknown {
        _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
      } else {
        openPrivacy("ListenEvent")
      }
    } else if !trusted {
      Focus.request()
      if !Focus.allowed { openPrivacy("Accessibility") }
    }
  }

  private func openPrivacy(_ section: String) {
    if let url = URL(
      string: "x-apple.systempreferences:com.apple.preference.security?Privacy_" + section)
    {
      NSWorkspace.shared.open(url)
    }
  }

  func toggle() {
    refresh()
    guard !preview, !shuttingDown, !conflict, !recording else { return }
    if !running {
      guard anyPower || needsHID else {
        lastEvent = "请先开启一项按键"
        return
      }
      guard permitted else {
        requestAccess()
        return
      }
    }
    running.toggle()
    reconnect()
    lastEvent = running ? "等待按键" : "监听已暂停"
  }

  func setEnabled(_ enabled: Bool, for action: TapAction) {
    bindings.setEnabled(enabled, for: action)
    save()
  }

  func assign(_ shortcut: Shortcut, to action: TapAction) -> Bool {
    guard bindings.assign(shortcut, to: action) else {
      lastEvent = "快捷键无效或已被占用"
      return false
    }
    save()
    return true
  }

  func reset() {
    bindings = Bindings()
    save()
    lastEvent = "已恢复默认快捷键"
  }

  private func save() {
    guard !preview else {
      lastEvent = "仅在本次预览中生效"
      return
    }
    bindings.save(to: .standard)
    if !permitted || (!anyPower && !needsHID) { running = false }
    reconnect()
    lastEvent = "已保存按键设置"
  }

  func setRecording(_ value: Bool) {
    guard recording != value else { return }
    recording = value
    reconnect()
  }

  func suspend(_ value: Bool) {
    sleeping = value
    reconnect()
  }

  func menuVisible(_ visible: Bool) {
    inMenu = visible
    pending = nil
  }

  func shutdown(_ done: @escaping @MainActor () -> Void) {
    shuttingDown = true
    running = false
    reconnect()
    loop.drain(done)
  }

  private func reconnect() {
    guard !preview else { return }
    pending = nil
    loop.stop()
    hid.stop()
    guard active else {
      let reason = conflict ? "其他版本正在运行" : recording ? "正在录制快捷键" : "已暂停"
      receiver = reason
      power = reason
      return
    }
    receiver = needsHID ? "正在查找接收器" : "配对键已关闭"
    power = anyPower ? "正在识别发射器" : "电源键已关闭"
    if needsHID { hid.start() }
    if anyPower { loop.start(self) }
  }

  func updatePower(_ status: Int32) {
    switch Int(status) {
    case Ready: power = "发射器已连接"
    case Busy: power = "已有内录，停录后自动重试"
    case Unsafe: power = "请关闭循环、开机及低电量自动内录，并开启按键内录和降噪"
    case NoSpace: power = "内录空间不足"
    case WrongDevice: power = "请只连接一台接收器和一个发射器"
    case HardwareError:
      running = false
      reconnect()
      power = "恢复失败，请检查内录和降噪"
      lastEvent = "请核对发射器后再启动"
    default: power = "等待接收器和发射器"
    }
  }

  private func target(_ action: TapAction, at time: Int) -> Focus? {
    guard active, !inMenu, bindings.enabled(action), time >= nextSend else { return nil }
    let key = bindings[action]
    return Focus.current(since: time, forFn: key == Shortcut(63), forReturn: key == Shortcut(36))
  }

  private func post(_ action: TapAction, to focus: Focus?) {
    let key = bindings[action]
    guard active, !inMenu, uptimeMS() >= nextSend, focus?.send(key) == true else {
      lastEvent = "焦点或输入状态变化，已跳过"
      return
    }
    if key == Shortcut(63) { nextSend = uptimeMS() + 25 }
    lastEvent = "已发送 " + key.keycaps.joined()
  }

  private func pair() {
    pending = nil
    post(.dictate, to: target(.dictate, at: uptimeMS()))
  }

  func capture(_ action: TapAction, at stamp: Int) {
    pending = target(action, at: stamp).map { (action, $0) }
  }

  func finish(_ action: TapAction, at stamp: Int, result: Int32) {
    defer { pending = nil }
    guard
      PowerDecision.mayPost(result: result, elapsed: uptimeMS() - stamp, active: active && !inMenu)
    else {
      lastEvent = "状态未确认或按键过近，已跳过"
      return
    }
    post(action, to: pending?.0 == action ? pending?.1 : nil)
  }
}
