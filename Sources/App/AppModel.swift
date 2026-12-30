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
  @Published private(set) var language: AppLanguage
  @Published private(set) var listensOnLaunch: Bool
  @Published private(set) var selectsMic: Bool
  @Published private(set) var telemetry: Telemetry?
  @Published private(set) var issue: DeviceIssue?
  @Published private(set) var lastTrigger: TapAction?
  @Published private(set) var triggerCount: UInt = 0
  @Published private(set) var hardwarePressed: TapAction?
  @Published private(set) var receiverState: DeviceStatus = .idle
  @Published private(set) var powerState: DeviceStatus = .idle
  @Published private var event: LastEvent = .none
  var receiver: String { issue?.title(language) ?? receiverState.text(in: language) }
  var power: String {
    issue == .quadChannel && running
      ? language.text("四声道模式下不可用", "Unavailable in four-channel mode")
      : powerState.text(in: language)
  }
  var lastEvent: String { event.text(in: language) }
  var receiverConnected: Bool { receiverState == .connected }
  var powerConnected: Bool { powerState == .connected }
  static let listensOnLaunchKey = "listensOnLaunch"
  static let selectsMicKey = "selectsMic"
  let preview: Bool
  private let defaults: UserDefaults?
  private var sleeping = false
  private var shuttingDown = false
  private var inMenu = false
  private var pending: (TapAction, Focus)?
  private var nextSend = 0
  private var activityToken: NSObjectProtocol?
  private var suspected: (issue: DeviceIssue, since: Int)?
  private let micInput = MicInput()
  private let loop = PowerLoop()
  private lazy var hid = Receiver(
    status: { [weak self] in self?.receiverState = $0 },
    tap: { [weak self] in self?.pair() },
    press: { [weak self] down in self?.hardwarePressed = down ? .dictate : nil })
  static let previousIDs: Set<String> = [
    "local.dji-vibe-mic", "local.dji-vibe-mic.power", "local.dji-vibe-mic.preview",
  ]

  init(preview: Bool = false, defaults: UserDefaults? = nil) {
    self.preview = preview
    let storage = preview ? nil : (defaults ?? UserDefaults.standard)
    self.defaults = storage
    language = storage?.string(forKey: AppLanguage.defaultsKey)
      .flatMap(AppLanguage.init(rawValue:)) ?? .preferred()
    bindings = storage.map(Bindings.load(from:)) ?? Bindings()
    listensOnLaunch = storage?.bool(forKey: Self.listensOnLaunchKey) ?? false
    selectsMic = storage?.bool(forKey: Self.selectsMicKey) ?? false
    if preview {
      telemetry = .sample
      receiverState = .preview
      powerState = .preview
    } else {
      refresh()
    }
  }

  func setLanguage(_ value: AppLanguage) {
    language = value
    defaults?.set(value.rawValue, forKey: AppLanguage.defaultsKey)
  }

  func setListensOnLaunch(_ value: Bool) {
    listensOnLaunch = value
    defaults?.set(value, forKey: Self.listensOnLaunchKey)
  }

  func setSelectsMic(_ value: Bool) {
    selectsMic = value
    defaults?.set(value, forKey: Self.selectsMicKey)
    if !preview { micInput.setEnabled(value) }
  }

  /// Interfaces appear one by one after plugging in, so a fault must last two seconds.
  func diagnose(_ found: DeviceIssue?, at now: Int = uptimeMS()) {
    guard let found else {
      suspected = nil
      if issue != nil { issue = nil }
      return
    }
    if suspected?.issue != found { suspected = (found, now) }
    if let since = suspected?.since, now - since >= 2000, issue != found { issue = found }
  }

  func updateTelemetry(_ value: Telemetry?) {
    telemetry = value
    let levels = value.map {
      "rx \($0.receiver.text(.english)), tx "
        + $0.transmitters.map { $0.battery.text(.english) }.joined(separator: " | ")
    }
    mic3Log.notice("Battery: \(levels ?? "none", privacy: .public)")
  }

  /// Called once per launch. Never prompts: missing access or a conflict leaves listening paused.
  func startOnLaunch() {
    if !preview && selectsMic { micInput.setEnabled(true) }
    refresh()
    guard listensOnLaunch, !running, !conflict, permitted, anyPower || needsHID else { return }
    toggle()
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
      requestInputMonitoring()
    } else if !trusted {
      requestAccessibility()
    }
  }

  func requestAccessibility() {
    refresh()
    guard !preview, !conflict, !shuttingDown, !trusted else { return }
    Focus.request()
    if !Focus.allowed { openPrivacy("Accessibility") }
  }

  func requestInputMonitoring() {
    refresh()
    guard !preview, !conflict, !shuttingDown, !monitored else { return }
    if IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeUnknown {
      _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
    } else {
      openPrivacy("ListenEvent")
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
        event = .needsAction
        return
      }
      guard permitted else {
        requestAccess()
        return
      }
    }
    running.toggle()
    reconnect()
    event = running ? .listening : .paused
  }

  func setEnabled(_ enabled: Bool, for action: TapAction) {
    bindings.setEnabled(enabled, for: action)
    save()
  }

  func assign(_ shortcut: Shortcut, to action: TapAction) -> Bool {
    guard bindings.assign(shortcut, to: action) else {
      event = .invalidShortcut
      return false
    }
    save()
    return true
  }

  func reset() {
    bindings = Bindings()
    save()
    event = .reset
  }

  private func save() {
    guard let defaults else {
      event = .previewOnly
      return
    }
    bindings.save(to: defaults)
    if !permitted || (!anyPower && !needsHID) { running = false }
    reconnect()
    event = .saved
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
    hardwarePressed = nil
    loop.stop()
    hid.stop()
    guard active else {
      if let token = activityToken {
        ProcessInfo.processInfo.endActivity(token)
        activityToken = nil
      }
      let reason: DeviceStatus = conflict ? .conflict : recording ? .recordingShortcut : .paused
      receiverState = reason
      powerState = reason
      telemetry = nil
      return
    }
    if activityToken == nil {
      activityToken = ProcessInfo.processInfo.beginActivity(
        options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
        reason: "Listening to DJI Mic 3 buttons"
      )
    }
    receiverState = needsHID ? .waitingForReceiver : .disabled
    powerState = anyPower ? .waitingForTransmitter : .disabled
    if needsHID { hid.start() }
    if anyPower { loop.start(self) } else { telemetry = nil }
  }

  func updatePower(_ status: Int32) {
    mic3Log.notice("Power bridge status: \(status,privacy:.public)")
    switch Int(status) {
    case Ready: powerState = .connected
    case Busy: powerState = .recording
    case Unsafe: powerState = .unsafeSettings
    case NoSpace: powerState = .full
    case WrongDevice: powerState = .wrongDevice
    case HardwareError:
      running = false
      reconnect()
      powerState = .restoreFailed
      event = .checkTransmitter
    default: powerState = .waitingForTransmitter
    }
  }

  private func target(_ action: TapAction, at time: Int) -> Focus? {
    guard active, !inMenu, bindings.enabled(action), time >= nextSend else { return nil }
    let key = bindings[action]
    return Focus.current(
      since: time, forFn: key == Shortcut(63), forModifierChord: key.isModifierChord,
      forReturn: key == Shortcut(36))
  }

  private func post(_ action: TapAction, to focus: Focus?, recheck: Bool = true) {
    let key = bindings[action]
    guard active, !inMenu, uptimeMS() >= nextSend, focus?.send(key, recheck: recheck) == true else {
      event = .inputChanged
      return
    }
    if key == Shortcut(63) {
      nextSend = uptimeMS() + 25
    } else if key.isModifierChord {
      nextSend = uptimeMS() + 20
    }
    didSend(action, key: key)
  }

  func didSend(_ action: TapAction, key: Shortcut) {
    event = .sent(key)
    lastTrigger = action
    triggerCount &+= 1
  }

  private func pair() {
    pending = nil
    post(.dictate, to: target(.dictate, at: uptimeMS()), recheck: false)
  }

  func capture(_ action: TapAction, at stamp: Int) {
    hardwarePressed = action
    pending = target(action, at: stamp).map { (action, $0) }
  }

  func finish(_ action: TapAction, at stamp: Int, result: Int32) {
    defer {
      pending = nil
      if hardwarePressed == action { hardwarePressed = nil }
    }
    guard
      PowerDecision.mayPost(result: result, elapsed: uptimeMS() - stamp, active: active && !inMenu)
    else {
      event = .skipped
      return
    }
    post(action, to: pending?.0 == action ? pending?.1 : nil)
  }
}
