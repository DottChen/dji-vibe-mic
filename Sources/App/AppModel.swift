import AppKit
import Combine
import IOKit.hid
import RemoteCore

nonisolated func uptimeMS() -> Int { Int(ProcessInfo.processInfo.systemUptime * 1000) }

enum SidebarTab: String, CaseIterable, Identifiable, Hashable {
  case shortcuts
  case daily
  case ai
  case device
  case general

  var id: String { rawValue }

  var isDeviceSection: Bool {
    self == .device || self == .general
  }

  func title(_ language: AppLanguage) -> String {
    switch self {
    case .shortcuts: language.text("按键控制", "Shortcuts")
    case .daily: language.text("每日录音", "Daily Journal")
    case .ai: language.text("转录与总结", "Transcription & Summary")
    case .device: language.text("设备与音频", "Device & Audio")
    case .general: language.text("通用与权限", "General")
    }
  }
}

/// A preview never touches permissions, user bindings, USB or keyboard output.
final class AppModel: ObservableObject {
  @Published var selectedTab: SidebarTab = .shortcuts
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
  @Published private(set) var transmitterConnected = false
  @Published private(set) var issue: DeviceIssue?
  @Published private(set) var interfaceHealth: InterfaceHealth = .empty
  @Published private(set) var currentInputName: String = ""
  @Published private(set) var cliStatus: LocalCLIStatus = .sample
  @Published private(set) var detectedModel: MicModel?
  @Published var previewModel: MicModel?
  @Published private(set) var lastTrigger: TapAction?
  @Published private(set) var triggerCount: UInt = 0
  @Published private(set) var hardwarePressed: TapAction?
  @Published private(set) var receiverState: DeviceStatus = .idle
  @Published private(set) var powerState: DeviceStatus = .idle
  @Published private var event: LastEvent = .none

  /// Real connected hardware model (falls back to Mic 3 when detached so power-bridge logic works).
  var hardwareModel: MicModel { detectedModel ?? .mic3 }
  /// Model displayed in the 3D stage and capability preview (manual preview overrides auto-detect).
  var displayedModel: MicModel { previewModel ?? detectedModel ?? .mic3 }
  var isManualPreview: Bool { previewModel != nil }
  var isAutoDetectedModel: Bool { previewModel == nil && detectedModel != nil }

  var receiver: String { issue?.title(language) ?? receiverState.text(in: language) }
  var power: String {
    if !hardwareModel.supportsPowerButtons && detectedModel != nil {
      return language.text("仅支持 DJI Mic 3", "DJI Mic 3 only")
    }
    return issue == .quadChannel && running
      ? language.text("四声道模式下不可用", "Unavailable in four-channel mode")
      : powerState.text(in: language)
  }
  var lastEvent: String { event.text(in: language) }
  var receiverConnected: Bool { receiverState == .connected }
  var powerConnected: Bool { powerState == .connected }
  var hasPermissionWarning: Bool {
    !preview
      && (!trusted || (needsHID && !monitored)
        || (dailyJournal.config.enabled && !dailyJournal.micAuthorized)
        || (dailyJournal.config.enabled && dailyJournal.config.captureSystemAudio
          && dailyJournal.systemAudioError != nil))
  }

  static let listensOnLaunchKey = "listensOnLaunch"
  static let selectsMicKey = "selectsMic"
  let preview: Bool
  let dailyJournal: DailyJournal
  private let defaults: UserDefaults?
  private var sleeping = false
  private var shuttingDown = false
  private var inMenu = false
  private var pending: (TapAction, Focus)?
  private var nextSend = 0
  private var activityToken: NSObjectProtocol?
  private var suspected: (issue: DeviceIssue, since: Int)?
  private var currentLoopMode: PowerLoop.Mode?
  private var txDisconnectWork: DispatchWorkItem?
  private let micInput = MicInput()
  private let loop = PowerLoop()
  private lazy var hid = Receiver(
    status: { [weak self] status in
      self?.receiverState = status
      self?.syncNonMic3AudioPresence()
    },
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
    dailyJournal = DailyJournal(preview: preview, defaults: storage)
    dailyJournal.languageProvider = { [weak self] in self?.language ?? .chinese }
    dailyJournal.onEnableChanged = { [weak self] in self?.reconnect() }
    if preview {
      telemetry = .sample
      transmitterConnected = true
      detectedModel = .mic3
      interfaceHealth = .sampleMic3
      currentInputName = "Wireless Mic Rx"
      cliStatus = .sample
      receiverState = .preview
      powerState = .preview
    } else {
      cliStatus = LocalCLIStatus.probe()
      refresh()
    }
  }

  func setLanguage(_ value: AppLanguage) {
    language = value
    defaults?.set(value.rawValue, forKey: AppLanguage.defaultsKey)
    if preview {
      dailyJournal.refreshPreviewLanguage(value)
    }
  }

  func setListensOnLaunch(_ value: Bool) {
    listensOnLaunch = value
    defaults?.set(value, forKey: Self.listensOnLaunchKey)
  }

  func setSelectsMic(_ value: Bool) {
    selectsMic = value
    defaults?.set(value, forKey: Self.selectsMicKey)
    if !preview {
      micInput.setEnabled(value)
      micInput.setTransmitterConnected(transmitterConnected)
      reconnect()
    }
  }

  func selectModel(_ model: MicModel?) {
    if let model, model == detectedModel {
      previewModel = nil
    } else {
      previewModel = model
    }
  }

  func stepModel(_ offset: Int) {
    let models = MicModel.allCases
    guard let index = models.firstIndex(of: displayedModel) else { return }
    let next = models[(index + offset + models.count) % models.count]
    selectModel(next)
  }

  func refreshCLIStatus() {
    guard !preview else { return }
    cliStatus = LocalCLIStatus.probe()
  }

  /// Updates live USB interface snapshot + debounced fault diagnosis.
  func updateInterfaceHealth(_ health: InterfaceHealth, at now: Int = uptimeMS()) {
    if interfaceHealth != health {
      interfaceHealth = health
    }
    if detectedModel != health.detectedModel {
      let previouslyAttached = detectedModel != nil
      detectedModel = health.detectedModel
      if health.detectedModel != nil && !previouslyAttached {
        // Real hardware plugged in -> snap back to auto-detected model.
        previewModel = nil
      }
      syncNonMic3AudioPresence()
      if !preview { reconnect() }
    }
    diagnose(health.issue, at: now)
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
    if hardwareModel.supportsTelemetry {
      updateTransmitterPresence(value?.hasTransmitter == true, immediate: false)
    }
    let levels = value.map {
      "rx \($0.receiver.text(.english)), tx "
        + $0.transmitters.map { $0.battery.text(.english) }.joined(separator: " | ")
    }
    mic3Log.notice("Battery: \(levels ?? "none", privacy: .public)")
  }

  /// Non-Mic-3 receivers lack the TX telemetry protocol; follow USB receiver audio presence instead.
  private func syncNonMic3AudioPresence() {
    guard !preview, let detected = detectedModel, !detected.supportsTelemetry else { return }
    let audioReady = interfaceHealth.attached && interfaceHealth.usbAudio
    updateTransmitterPresence(audioReady, immediate: !audioReady)
  }

  /// Debounces transmitter disconnect briefly so mode switches or transient USB resets do not
  /// flap the default microphone or split a live recording.
  private func updateTransmitterPresence(_ rawConnected: Bool, immediate: Bool) {
    txDisconnectWork?.cancel()
    txDisconnectWork = nil
    if rawConnected {
      if !transmitterConnected {
        transmitterConnected = true
        micInput.setTransmitterConnected(true)
        dailyJournal.setTransmitterConnected(true)
      }
    } else if transmitterConnected {
      if immediate {
        transmitterConnected = false
        micInput.setTransmitterConnected(false)
        dailyJournal.setTransmitterConnected(false)
      } else {
        let work = DispatchWorkItem { [weak self] in
          MainActor.assumeIsolated {
            guard let self else { return }
            if self.hardwareModel.supportsTelemetry, self.telemetry?.hasTransmitter == true { return }
            self.transmitterConnected = false
            self.micInput.setTransmitterConnected(false)
            self.dailyJournal.setTransmitterConnected(false)
          }
        }
        txDisconnectWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.5, execute: work)
      }
    }
  }

  /// Called once per launch. Never prompts: missing access or a conflict leaves listening paused.
  func startOnLaunch() {
    if !preview && selectsMic { micInput.setEnabled(true) }
    refresh()
    reconnect()
    guard listensOnLaunch, !running, !conflict, permitted, anyPower || needsHID else { return }
    toggle()
  }

  var needsHID: Bool { bindings.enabled(.dictate) }
  var anyPower: Bool { bindings.enabled(.send) || bindings.enabled(.undo) }
  var permitted: Bool { trusted && (!needsHID || monitored) }
  private var needsMonitorOnly: Bool {
    !preview && !shuttingDown && !sleeping && !conflict && hardwareModel.supportsTelemetry
      && (selectsMic || dailyJournal.config.enabled || interfaceHealth.attached)
  }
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
    let input = MicInput.currentInputName() ?? ""
    if input != currentInputName { currentInputName = input }
    dailyJournal.refreshMicAuthorization()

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

  func recheckHardware() {
    guard !preview else { return }
    refresh()
    refreshCLIStatus()
    updateInterfaceHealth(DeviceIssue.inspect())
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
        selectedTab = .general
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
    dailyJournal.shutdown { [weak self] in
      guard let self else {
        done()
        return
      }
      self.loop.drain(done)
    }
  }

  private func reconnect() {
    guard !preview else { return }
    pending = nil
    hardwarePressed = nil
    hid.stop()

    let powerSupported = hardwareModel.supportsPowerButtons
    let desiredLoopMode: PowerLoop.Mode? =
      if active && anyPower && powerSupported {
        .buttons
      } else if needsMonitorOnly {
        .monitor
      } else {
        nil
      }

    if active || desiredLoopMode != nil {
      if activityToken == nil {
        activityToken = ProcessInfo.processInfo.beginActivity(
          options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
          reason: "Listening to DJI microphone"
        )
      }
    } else if let token = activityToken {
      ProcessInfo.processInfo.endActivity(token)
      activityToken = nil
    }

    if active {
      receiverState = needsHID ? .waitingForReceiver : .disabled
      powerState = (anyPower && powerSupported) ? .waitingForTransmitter : .disabled
      if needsHID { hid.start() }
    } else {
      let reason: DeviceStatus = conflict ? .conflict : recording ? .recordingShortcut : .paused
      receiverState = reason
      powerState = reason
    }

    if let mode = desiredLoopMode {
      if currentLoopMode != mode || mode == .buttons {
        currentLoopMode = mode
        loop.start(self, mode: mode)
      }
    } else {
      currentLoopMode = nil
      loop.stop()
      telemetry = nil
      if hardwareModel.supportsTelemetry {
        updateTransmitterPresence(false, immediate: true)
      }
    }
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

  private func isGlobalAction(_ action: TapAction, key: Shortcut) -> Bool {
    if key == Shortcut(36) { return false }
    let isModifiedSpace = key.key == 49 && !key.effectiveSidedModifiers.isEmpty
    return action == .dictate || key.standalone != nil || key.isModifierChord
      || key.isFunctionKey || key.usesFn || isModifiedSpace
  }

  private func target(_ action: TapAction, at time: Int) -> Focus? {
    guard active, !inMenu, bindings.enabled(action), time >= nextSend else { return nil }
    let key = bindings[action]
    let global = isGlobalAction(action, key: key)
    return Focus.current(
      since: time,
      forFn: key.key == 63 && key.standalone != nil,
      forModifierChord: key.isModifierChord || key.standalone != nil,
      forGlobalKey: global,
      forReturn: key == Shortcut(36))
  }

  private func post(_ action: TapAction, to focus: Focus?, recheck: Bool = true) {
    let key = bindings[action]
    let global = isGlobalAction(action, key: key)
    guard active, !inMenu, uptimeMS() >= nextSend,
      focus?.send(key, isGlobalHotkey: global, recheck: recheck) == true
    else {
      event = .inputChanged
      return
    }
    if key.isDoubleTap {
      nextSend = uptimeMS() + 150
    } else if key == Shortcut(63) {
      nextSend = uptimeMS() + 25
    } else if key.isModifierChord || key.standalone != nil {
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
