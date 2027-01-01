import AVFoundation
import Accelerate
import AppKit
import CoreAudio
import Darwin
import Foundation

/// Identifies dedicated macOS music players (QQ Music, Spotify, Apple Music, NetEase Cloud Music, etc.)
/// across main bundles, Electron/CEF helpers, parent PIDs, and launchd-spawned WebKit GPU helpers so
/// CoreAudio Process Tap can exclude them cleanly without touching meetings, calls, or browser talks.
nonisolated enum MusicAppExclusion {
  struct Rule: Sendable {
    let id: String
    let nameZH: String
    let nameEN: String
    let bundlePrefixes: [String]
    let webKitNamePrefixes: [String]
  }

  static let rules: [Rule] = [
    Rule(
      id: "qqmusic", nameZH: "QQ音乐", nameEN: "QQ Music",
      bundlePrefixes: ["com.tencent.qqmusic"],
      webKitNamePrefixes: ["qq音乐", "qqmusic"]),
    Rule(
      id: "spotify", nameZH: "Spotify", nameEN: "Spotify",
      bundlePrefixes: ["com.spotify."],
      webKitNamePrefixes: ["spotify"]),
    Rule(
      id: "applemusic", nameZH: "Apple Music", nameEN: "Apple Music",
      bundlePrefixes: ["com.apple.music", "com.apple.itunes"],
      webKitNamePrefixes: ["music ", "音乐 "]),
    Rule(
      id: "netease", nameZH: "网易云音乐", nameEN: "NetEase Music",
      bundlePrefixes: ["com.netease.163music"],
      webKitNamePrefixes: ["网易云音乐", "neteasemusic"]),
    Rule(
      id: "soda", nameZH: "汽水音乐", nameEN: "Soda Music",
      bundlePrefixes: ["com.luna.music", "com.bytedance.luna", "com.soda.music"],
      webKitNamePrefixes: ["汽水音乐", "soda music"]),
    Rule(
      id: "kugou", nameZH: "酷狗音乐", nameEN: "KuGou Music",
      bundlePrefixes: ["com.kugou."],
      webKitNamePrefixes: ["酷狗音乐", "kugou"]),
    Rule(
      id: "kuwo", nameZH: "酷我音乐", nameEN: "KuWo Music",
      bundlePrefixes: ["com.kuwo."],
      webKitNamePrefixes: ["酷我音乐", "kuwo"]),
    Rule(
      id: "tidal", nameZH: "TIDAL", nameEN: "TIDAL",
      bundlePrefixes: ["com.tidal."],
      webKitNamePrefixes: ["tidal "]),
    Rule(
      id: "ytmusic", nameZH: "YouTube Music", nameEN: "YouTube Music",
      bundlePrefixes: ["com.github.th-ch.youtube-music", "app.ytmdesktop.", "com.pear.youtube-music"],
      webKitNamePrefixes: ["youtube music"]),
    Rule(
      id: "deezer", nameZH: "Deezer", nameEN: "Deezer",
      bundlePrefixes: ["com.deezer."],
      webKitNamePrefixes: ["deezer"]),
    Rule(
      id: "amazonmusic", nameZH: "Amazon Music", nameEN: "Amazon Music",
      bundlePrefixes: ["com.amazon.music"],
      webKitNamePrefixes: ["amazon music"]),
    Rule(
      id: "soundcloud", nameZH: "SoundCloud", nameEN: "SoundCloud",
      bundlePrefixes: ["com.soundcloud."],
      webKitNamePrefixes: ["soundcloud"]),
    Rule(
      id: "vox", nameZH: "VOX", nameEN: "VOX",
      bundlePrefixes: ["com.coppertino.vox"],
      webKitNamePrefixes: []),
    Rule(
      id: "audirvana", nameZH: "Audirvana", nameEN: "Audirvana",
      bundlePrefixes: ["com.audirvana."],
      webKitNamePrefixes: []),
    Rule(
      id: "doppler", nameZH: "Doppler", nameEN: "Doppler",
      bundlePrefixes: ["co.brushedtype.doppler"],
      webKitNamePrefixes: []),
    Rule(
      id: "swinsian", nameZH: "Swinsian", nameEN: "Swinsian",
      bundlePrefixes: ["com.swinsian."],
      webKitNamePrefixes: []),
  ]

  private static func matchesBundle(_ bundleID: String, rule: Rule) -> Bool {
    let low = bundleID.lowercased()
    guard !low.isEmpty else { return false }
    for prefix in rule.bundlePrefixes {
      if prefix.hasSuffix(".") {
        if low.hasPrefix(prefix) { return true }
      } else {
        if low == prefix || low.hasPrefix(prefix + ".") || low.hasPrefix(prefix + "mac")
          || low.hasPrefix(prefix + "-")
        {
          return true
        }
      }
    }
    return false
  }

  /// Pure matching function for unit tests & live CoreAudio process filtering.
  static func match(
    bundleID: String,
    parentBundleID: String = "",
    localizedName: String = ""
  ) -> Rule? {
    for rule in rules {
      if matchesBundle(bundleID, rule: rule) || matchesBundle(parentBundleID, rule: rule) {
        return rule
      }
    }
    // WebKit GPU / WebContent helpers (e.g. "QQ音乐 Graphics and Media") are spawned by launchd
    // with bundleID `com.apple.WebKit.GPU` and carry the host app name in localizedName.
    let lowBundle = bundleID.lowercased()
    if lowBundle.isEmpty || lowBundle.hasPrefix("com.apple.webkit.") {
      let lowName = localizedName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      if !lowName.isEmpty {
        for rule in rules {
          for prefix in rule.webKitNamePrefixes where lowName.hasPrefix(prefix) {
            return rule
          }
        }
      }
    }
    return nil
  }

  static func parentPID(of pid: pid_t) -> pid_t? {
    guard pid > 1 else { return nil }
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
    let got = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size)
    guard got == size, info.pbi_ppid > 1 else { return nil }
    return pid_t(info.pbi_ppid)
  }
}

nonisolated enum SystemAudioState: Equatable, Sendable {
  case inactive
  case active
  case receivingAudio
  case failed(String)

  var isRunning: Bool {
    switch self {
    case .active, .receivingAudio: true
    case .inactive, .failed: false
    }
  }
}

/// Captures system playback audio (Zoom / Tencent Meeting / browser / AirPods / speakers) natively
/// via macOS CoreAudio Process Tap (`AudioHardwareCreateProcessTap`) — no virtual audio driver,
/// no Screen Recording permission, and no AirPods HFP microphone takeover.
/// Feeds directly into Apple's on-device `SoundAnalysis` neural human-speech gate so BGM, music,
/// and notification sounds are discarded while spoken voices are captured cleanly.
nonisolated final class SystemAudioCapture: @unchecked Sendable {
  private let queue = DispatchQueue(label: "mic3.daily.systemAudio", qos: .utility)

  private var tapID: AudioObjectID = AudioObjectID(kAudioObjectUnknown)
  private var aggregateID: AudioObjectID = AudioObjectID(kAudioObjectUnknown)
  private var ioProcID: AudioDeviceIOProcID?
  private var tapFormat = AudioStreamBasicDescription()

  private var defaultOutputListener: AudioObjectPropertyListenerBlock?
  private var processListListener: AudioObjectPropertyListenerBlock?
  private var watchedOutputDeviceID: AudioObjectID = AudioObjectID(kAudioObjectUnknown)
  private var sampleRateListener: AudioObjectPropertyListenerBlock?
  private var rebuildWork: DispatchWorkItem?
  private var idleTimer: DispatchSourceTimer?

  private var excludeMusicApps = true
  private var feedsEchoReference = false
  private var activeExcludedProcessIDs: Set<AudioObjectID> = []
  private var lastReportedMusicApps: [MusicAppExclusion.Rule] = []

  private var gate = StreamingVoiceGate()
  private var neuralTracker: LiveNeuralSpeechTracker?
  private var converter: AVAudioConverter?
  private var activeFile: AVAudioFile?
  private var activeURL: URL?
  private var activeStart: Date?

  private var running = false
  private var workDir: URL?
  private var lastCallbackAt = Date.distantPast
  private var lastMeterUpdate = Date.distantPast
  private var lastActiveAudioMark: Date?
  private var accumulatedActiveRawSeconds: Double = 0
  private var accumulatedRawAnchor: Date?
  private var signalConfirmed = false

  private var onChunkReady: (@Sendable (CompletedLiveChunk) -> Void)?
  private var onMeter: (@Sendable (Float, Bool) -> Void)?
  private var onRawElapsed: (@Sendable (Double, Date) -> Void)?
  private var onSignalConfirmed: (@Sendable () -> Void)?
  private var onExcludedAppsChanged: (@Sendable ([MusicAppExclusion.Rule]) -> Void)?
  private var onError: (@Sendable (String) -> Void)?

  private static let systemObject = AudioObjectID(kAudioObjectSystemObject)
  private static let format16k = AVAudioFormat(
    commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!

  func start(
    workDirectory: URL,
    excludeMusicApps: Bool = true,
    feedsEchoReference: Bool = false,
    onChunkReady: @escaping @Sendable (CompletedLiveChunk) -> Void,
    onMeter: @escaping @Sendable (Float, Bool) -> Void,
    onRawElapsed: @escaping @Sendable (Double, Date) -> Void,
    onSignalConfirmed: @escaping @Sendable () -> Void,
    onExcludedAppsChanged: @escaping @Sendable ([MusicAppExclusion.Rule]) -> Void = { _ in },
    onError: @escaping @Sendable (String) -> Void
  ) {
    queue.async { [self] in
      stopLocked()
      self.workDir = workDirectory
      self.excludeMusicApps = excludeMusicApps
      self.feedsEchoReference = feedsEchoReference
      self.onChunkReady = onChunkReady
      self.onMeter = onMeter
      self.onRawElapsed = onRawElapsed
      self.onSignalConfirmed = onSignalConfirmed
      self.onExcludedAppsChanged = onExcludedAppsChanged
      self.onError = onError
      self.gate = StreamingVoiceGate()
      self.neuralTracker = LiveNeuralSpeechTracker(format: Self.format16k)
      self.signalConfirmed = false
      self.lastCallbackAt = Date.distantPast
      self.lastActiveAudioMark = nil
      self.accumulatedActiveRawSeconds = 0
      self.accumulatedRawAnchor = nil
      self.activeExcludedProcessIDs = []
      self.lastReportedMusicApps = []

      do {
        try FileManager.default.createDirectory(
          at: workDirectory, withIntermediateDirectories: true)
        try startTapLocked()
        running = true
        if feedsEchoReference {
          AcousticEchoGuard.shared.setSystemCaptureActive(true, source: "systemCapture")
          AcousticEchoCanceller.shared.setReferenceActive(true, source: "systemCapture")
        }
        installDeviceListenersLocked()
        startIdleWatchdogLocked()
      } catch {
        let message = error.localizedDescription
        stopLocked()
        onError(message)
      }
    }
  }

  func setExcludeMusicApps(_ enabled: Bool, feedsEchoReference: Bool) {
    queue.async { [self] in
      let changed = self.excludeMusicApps != enabled || self.feedsEchoReference != feedsEchoReference
      guard changed else { return }
      let prevFeed = self.feedsEchoReference
      self.excludeMusicApps = enabled
      self.feedsEchoReference = feedsEchoReference
      guard self.running else { return }
      if feedsEchoReference && !prevFeed {
        AcousticEchoGuard.shared.setSystemCaptureActive(true, source: "systemCapture")
        AcousticEchoCanceller.shared.setReferenceActive(true, source: "systemCapture")
      } else if !feedsEchoReference && prevFeed {
        AcousticEchoGuard.shared.setSystemCaptureActive(false, source: "systemCapture")
        AcousticEchoCanceller.shared.setReferenceActive(false, source: "systemCapture")
      }
      self.scheduleRebuildLocked(delay: 0.25)
    }
  }

  func stop(completion: (@Sendable () -> Void)? = nil) {
    queue.async { [self] in
      stopLocked()
      completion?()
    }
  }

  // MARK: - CoreAudio Process Tap Lifecycle

  private func startTapLocked() throws {
    tearDownCoreAudioLocked()

    let resolved = Self.resolveExcludedProcesses(excludeMusicApps: excludeMusicApps)
    activeExcludedProcessIDs = Set(resolved.objectIDs)
    if resolved.musicApps.map(\.id) != lastReportedMusicApps.map(\.id) {
      lastReportedMusicApps = resolved.musicApps
      onExcludedAppsChanged?(resolved.musicApps)
    }

    let tapDesc = CATapDescription(stereoGlobalTapButExcludeProcesses: resolved.objectIDs)
    tapDesc.name = "VibeMic System Audio"
    tapDesc.isPrivate = true
    tapDesc.muteBehavior = .unmuted

    var newTapID = AudioObjectID(kAudioObjectUnknown)
    let tapStatus = AudioHardwareCreateProcessTap(tapDesc, &newTapID)
    guard tapStatus == noErr, newTapID != AudioObjectID(kAudioObjectUnknown) else {
      throw NSError(
        domain: "VibeMic.SystemAudio", code: Int(tapStatus),
        userInfo: [
          NSLocalizedDescriptionKey: Self.friendlyCoreAudioError(
            step: "AudioHardwareCreateProcessTap", status: tapStatus)
        ])
    }
    tapID = newTapID

    let tapUID = Self.tapUID(for: newTapID) ?? tapDesc.uuid.uuidString
    let aggUID = "io.github.dji-vibe-mic.system-tap.\(UUID().uuidString)"

    // Prefer a pure tap-only private aggregate device (never touches AirPods input / HFP).
    var newAggID = AudioObjectID(kAudioObjectUnknown)
    var aggStatus = createAggregateDevice(
      uid: aggUID, tapUID: tapUID, clockDeviceUID: nil, outDeviceID: &newAggID)
    if aggStatus != noErr || newAggID == AudioObjectID(kAudioObjectUnknown) {
      // Fallback: anchor clock to default output UID without attaching its input stream.
      if let outUID = Self.defaultOutputDeviceUID() {
        aggStatus = createAggregateDevice(
          uid: aggUID, tapUID: tapUID, clockDeviceUID: outUID, outDeviceID: &newAggID)
      }
    }
    guard aggStatus == noErr, newAggID != AudioObjectID(kAudioObjectUnknown) else {
      tearDownCoreAudioLocked()
      throw NSError(
        domain: "VibeMic.SystemAudio", code: Int(aggStatus),
        userInfo: [
          NSLocalizedDescriptionKey: Self.friendlyCoreAudioError(
            step: "AudioHardwareCreateAggregateDevice", status: aggStatus)
        ])
    }
    aggregateID = newAggID

    let resolvedFormat =
      Self.streamFormat(for: newAggID, scope: kAudioDevicePropertyScopeInput)
      ?? Self.tapStreamFormat(for: newTapID)
    guard let asbd = resolvedFormat, asbd.mSampleRate > 0, asbd.mChannelsPerFrame > 0 else {
      tearDownCoreAudioLocked()
      throw NSError(
        domain: "VibeMic.SystemAudio", code: -1,
        userInfo: [NSLocalizedDescriptionKey: "Invalid CoreAudio tap stream format"])
    }
    tapFormat = asbd

    let monoHw = AVAudioFormat(
      commonFormat: .pcmFormatFloat32, sampleRate: asbd.mSampleRate, channels: 1,
      interleaved: false)!
    converter = asbd.mSampleRate == 16_000 ? nil : AVAudioConverter(from: monoHw, to: Self.format16k)

    var procID: AudioDeviceIOProcID?
    let capturedFormat = asbd
    // Pass `nil` for dispatchQueue so CoreAudio invokes the block directly on its IO thread
    // and we immediately copy & dispatch async to `queue` — preventing any AudioDeviceStop deadlock.
    let ioStatus = AudioDeviceCreateIOProcIDWithBlock(&procID, newAggID, nil) {
      [weak self] _, inInputData, _, _, _ in
      guard let self else { return }
      let mono = Self.extractMonoSamples(from: inInputData, format: capturedFormat)
      guard !mono.isEmpty else { return }
      let now = Date()
      let uptime = ProcessInfo.processInfo.systemUptime
      let rate = capturedFormat.mSampleRate
      self.queue.async {
        self.processSamplesLocked(mono, sampleRate: rate, at: now, uptime: uptime)
      }
    }
    guard ioStatus == noErr, let procID else {
      tearDownCoreAudioLocked()
      throw NSError(
        domain: "VibeMic.SystemAudio", code: Int(ioStatus),
        userInfo: [
          NSLocalizedDescriptionKey: Self.friendlyCoreAudioError(
            step: "AudioDeviceCreateIOProcIDWithBlock", status: ioStatus)
        ])
    }
    ioProcID = procID

    let startStatus = AudioDeviceStart(newAggID, procID)
    guard startStatus == noErr else {
      tearDownCoreAudioLocked()
      throw NSError(
        domain: "VibeMic.SystemAudio", code: Int(startStatus),
        userInfo: [
          NSLocalizedDescriptionKey: Self.friendlyCoreAudioError(
            step: "AudioDeviceStart", status: startStatus)
        ])
    }
  }

  private func createAggregateDevice(
    uid: String,
    tapUID: String,
    clockDeviceUID: String?,
    outDeviceID: inout AudioObjectID
  ) -> OSStatus {
    var desc: [String: Any] = [
      kAudioAggregateDeviceNameKey: "VibeMic System Audio Tap",
      kAudioAggregateDeviceUIDKey: uid,
      kAudioAggregateDeviceIsPrivateKey: true,
      kAudioAggregateDeviceIsStackedKey: false,
      kAudioAggregateDeviceTapAutoStartKey: true,
      kAudioAggregateDeviceTapListKey: [
        [
          kAudioSubTapUIDKey: tapUID,
          kAudioSubTapDriftCompensationKey: true,
        ]
      ],
    ]
    if let clockDeviceUID {
      desc[kAudioAggregateDeviceClockDeviceKey] = clockDeviceUID
    }
    return AudioHardwareCreateAggregateDevice(desc as CFDictionary, &outDeviceID)
  }

  private func tearDownCoreAudioLocked() {
    if aggregateID != AudioObjectID(kAudioObjectUnknown), let proc = ioProcID {
      _ = AudioDeviceStop(aggregateID, proc)
      _ = AudioDeviceDestroyIOProcID(aggregateID, proc)
      ioProcID = nil
    }
    if aggregateID != AudioObjectID(kAudioObjectUnknown) {
      _ = AudioHardwareDestroyAggregateDevice(aggregateID)
      aggregateID = AudioObjectID(kAudioObjectUnknown)
    }
    if tapID != AudioObjectID(kAudioObjectUnknown) {
      _ = AudioHardwareDestroyProcessTap(tapID)
      tapID = AudioObjectID(kAudioObjectUnknown)
    }
    converter = nil
  }

  // MARK: - Device Switch & AirPods Sample-Rate Watchers

  private func installDeviceListenersLocked() {
    removeDeviceListenersLocked()

    let outBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
      self?.queue.async { [weak self] in
        self?.scheduleRebuildLocked()
      }
    }
    defaultOutputListener = outBlock
    var outAddr = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyDefaultOutputDevice,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain)
    AudioObjectAddPropertyListenerBlock(Self.systemObject, &outAddr, queue, outBlock)

    let procBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
      self?.queue.async { [weak self] in
        self?.handleProcessListChangedLocked()
      }
    }
    processListListener = procBlock
    var procAddr = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyProcessObjectList,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain)
    AudioObjectAddPropertyListenerBlock(Self.systemObject, &procAddr, queue, procBlock)

    attachSampleRateListenerToCurrentOutputLocked()
  }

  private func handleProcessListChangedLocked() {
    guard running, excludeMusicApps else { return }
    let next = Self.resolveExcludedProcesses(excludeMusicApps: true)
    let nextSet = Set(next.objectIDs)
    guard nextSet != activeExcludedProcessIDs else { return }
    scheduleRebuildLocked(delay: 0.35)
  }

  private func attachSampleRateListenerToCurrentOutputLocked() {
    detachSampleRateListenerLocked()
    guard let outDev = Self.defaultOutputDeviceID() else { return }
    watchedOutputDeviceID = outDev
    let srBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
      self?.queue.async { [weak self] in
        self?.scheduleRebuildLocked()
      }
    }
    sampleRateListener = srBlock
    var srAddr = AudioObjectPropertyAddress(
      mSelector: kAudioDevicePropertyNominalSampleRate,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain)
    AudioObjectAddPropertyListenerBlock(outDev, &srAddr, queue, srBlock)
  }

  private func detachSampleRateListenerLocked() {
    if watchedOutputDeviceID != AudioObjectID(kAudioObjectUnknown), let block = sampleRateListener {
      var srAddr = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyNominalSampleRate,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
      AudioObjectRemovePropertyListenerBlock(watchedOutputDeviceID, &srAddr, queue, block)
    }
    watchedOutputDeviceID = AudioObjectID(kAudioObjectUnknown)
    sampleRateListener = nil
  }

  private func removeDeviceListenersLocked() {
    rebuildWork?.cancel()
    rebuildWork = nil
    if let block = defaultOutputListener {
      var outAddr = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultOutputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
      AudioObjectRemovePropertyListenerBlock(Self.systemObject, &outAddr, queue, block)
      defaultOutputListener = nil
    }
    if let block = processListListener {
      var procAddr = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyProcessObjectList,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
      AudioObjectRemovePropertyListenerBlock(Self.systemObject, &procAddr, queue, block)
      processListListener = nil
    }
    detachSampleRateListenerLocked()
  }

  private func scheduleRebuildLocked(delay: TimeInterval = 0.65) {
    guard running else { return }
    rebuildWork?.cancel()
    let work = DispatchWorkItem { [weak self] in
      guard let self, self.running else { return }
      self.flushGateLocked(at: Date())
      do {
        try self.startTapLocked()
        self.attachSampleRateListenerToCurrentOutputLocked()
      } catch {
        let message = error.localizedDescription
        self.stopLocked()
        self.onError?(message)
      }
    }
    rebuildWork = work
    queue.asyncAfter(deadline: .now() + delay, execute: work)
  }

  // MARK: - Idle Watchdog (handles TapAutoStart pausing when playback stops)

  private func startIdleWatchdogLocked() {
    idleTimer?.cancel()
    let timer = DispatchSource.makeTimerSource(queue: queue)
    timer.schedule(deadline: .now() + 0.5, repeating: 0.5)
    timer.setEventHandler { [weak self] in
      guard let self, self.running else { return }
      let now = Date()
      let silenceAge = now.timeIntervalSince(self.lastCallbackAt)
      if self.gate.isVoiceActive && silenceAge >= 2.6 {
        self.flushGateLocked(at: now)
      }
      if silenceAge >= 0.45 && self.lastCallbackAt != .distantPast {
        self.onMeter?(0, false)
        self.flushAccumulatedRawLocked()
      }
    }
    idleTimer = timer
    timer.resume()
  }

  // MARK: - Audio Processing & Neural Speech Gate

  private func processSamplesLocked(
    _ mono: [Float], sampleRate: Double, at now: Date, uptime: Double
  ) {
    guard running, !mono.isEmpty else { return }
    lastCallbackAt = now

    var sumSq: Float = 0
    vDSP_svesq(mono, 1, &sumSq, vDSP_Length(mono.count))
    let rms = sqrt(sumSq / Float(mono.count))
    if rms > 1e-6 {
      if !signalConfirmed {
        signalConfirmed = true
        onSignalConfirmed?()
      }
      let bufDur = Double(mono.count) / max(1, sampleRate)
      if accumulatedRawAnchor == nil { accumulatedRawAnchor = now }
      accumulatedActiveRawSeconds += bufDur
      if accumulatedActiveRawSeconds >= 5.0 {
        flushAccumulatedRawLocked()
      }
    }

    let samples16k: [Float]
    if let converter {
      samples16k = VoiceActivityDetector.resampleTo16k(
        mono, fromRate: sampleRate, converter: converter, targetFormat: Self.format16k)
    } else {
      samples16k = mono
    }
    guard !samples16k.isEmpty else { return }

    if feedsEchoReference {
      AcousticEchoGuard.shared.pushSystemSamples(samples16k, at: now)
      AcousticEchoCanceller.shared.pushReferenceSamples(samples16k, endUptime: uptime)
    }
    neuralTracker?.analyze(samples16k)
    let neuralSnapshot = neuralTracker?.current

    let events = gate.feed(samples16k, now: now, neural: neuralSnapshot, profile: .systemAudio)
    for event in events { handleGateEventLocked(event) }

    if now.timeIntervalSince(lastMeterUpdate) >= 0.12 {
      lastMeterUpdate = now
      onMeter?(gate.lastLevel, gate.isVoiceActive)
    }
  }

  private func flushAccumulatedRawLocked() {
    guard accumulatedActiveRawSeconds >= 0.2, let anchor = accumulatedRawAnchor else { return }
    let seconds = accumulatedActiveRawSeconds
    accumulatedActiveRawSeconds = 0
    accumulatedRawAnchor = nil
    onRawElapsed?(seconds, anchor)
  }

  private func handleGateEventLocked(_ event: StreamingVoiceGate.Output) {
    switch event {
    case .opened(let startDate, let samples):
      closeActiveFileLocked(delete: true)
      guard let workDir else { return }
      let dayKey = DailyStorage.dayKey(for: startDate)
      let dir = workDir.appendingPathComponent(dayKey, isDirectory: true)
      try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      let stamp = Int64(startDate.timeIntervalSince1970 * 1000)
      let url = dir.appendingPathComponent("sys-\(stamp).wav")
      do {
        let file = try AVAudioFile(
          forWriting: url, settings: Self.format16k.settings,
          commonFormat: .pcmFormatFloat32, interleaved: false)
        activeFile = file
        activeURL = url
        activeStart = startDate
        writeSamplesLocked(samples, to: file)
      } catch {
        onError?(error.localizedDescription)
      }

    case .append(let samples):
      if let file = activeFile {
        writeSamplesLocked(samples, to: file)
      }

    case .closed(let endDate, let voicedDuration):
      let url = activeURL
      let start = activeStart
      closeActiveFileLocked(delete: false)
      if let url, let start {
        let raw = max(voicedDuration, endDate.timeIntervalSince(start))
        onChunkReady?(
          CompletedLiveChunk(
            url: url, startDate: start, endDate: endDate,
            rawDuration: raw, voicedDuration: voicedDuration))
      }

    case .discarded:
      closeActiveFileLocked(delete: true)
    }
  }

  private func writeSamplesLocked(_ samples: [Float], to file: AVAudioFile) {
    guard !samples.isEmpty,
      let buffer = AVAudioPCMBuffer(
        pcmFormat: Self.format16k, frameCapacity: AVAudioFrameCount(samples.count))
    else { return }
    buffer.frameLength = AVAudioFrameCount(samples.count)
    if let dst = buffer.floatChannelData?[0] {
      samples.withUnsafeBufferPointer { src in
        dst.update(from: src.baseAddress!, count: samples.count)
      }
    }
    try? file.write(from: buffer)
  }

  private func flushGateLocked(at now: Date) {
    for event in gate.flush(at: now) { handleGateEventLocked(event) }
  }

  private func closeActiveFileLocked(delete: Bool) {
    let url = activeURL
    activeFile = nil
    activeURL = nil
    activeStart = nil
    if delete, let url {
      try? FileManager.default.removeItem(at: url)
    }
  }

  private func stopLocked() {
    let now = Date()
    if running {
      flushAccumulatedRawLocked()
    }
    running = false
    if feedsEchoReference {
      AcousticEchoGuard.shared.setSystemCaptureActive(false, source: "systemCapture")
      AcousticEchoCanceller.shared.setReferenceActive(false, source: "systemCapture")
    }
    activeExcludedProcessIDs = []
    if !lastReportedMusicApps.isEmpty {
      lastReportedMusicApps = []
      onExcludedAppsChanged?([])
    }
    idleTimer?.cancel()
    idleTimer = nil
    removeDeviceListenersLocked()
    tearDownCoreAudioLocked()
    neuralTracker?.stop()
    neuralTracker = nil
    flushGateLocked(at: now)
    onMeter?(0, false)
  }

  // MARK: - Pure PCM Extraction (Testable)

  /// Converts a CoreAudio `AudioBufferList` (interleaved or non-interleaved Float32 / Int16)
  /// into smart-mono Float32 samples without -6 dB attenuation when only one channel is active.
  static func extractMonoSamples(
    from inputList: UnsafePointer<AudioBufferList>,
    format: AudioStreamBasicDescription
  ) -> [Float] {
    let abl = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inputList))
    guard !abl.isEmpty else { return [] }

    let isFloat = (format.mFormatFlags & kAudioFormatFlagIsFloat) != 0 && format.mBitsPerChannel == 32
    let isInt16 =
      (format.mFormatFlags & kAudioFormatFlagIsSignedInteger) != 0 && format.mBitsPerChannel == 16
    guard isFloat || isInt16 else { return [] }

    let nonInterleaved =
      abl.count > 1 || (format.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0

    if nonInterleaved {
      var channelSlices: [[Float]] = []
      var energies: [Float] = []
      channelSlices.reserveCapacity(abl.count)
      energies.reserveCapacity(abl.count)
      for buf in abl {
        guard let mData = buf.mData, buf.mDataByteSize > 0 else { continue }
        let slice: [Float]
        if isFloat {
          let count = Int(buf.mDataByteSize) / MemoryLayout<Float>.stride
          let ptr = mData.assumingMemoryBound(to: Float.self)
          slice = Array(UnsafeBufferPointer(start: ptr, count: count))
        } else {
          let count = Int(buf.mDataByteSize) / MemoryLayout<Int16>.stride
          let ptr = mData.assumingMemoryBound(to: Int16.self)
          let scale: Float = 1.0 / 32768.0
          slice = (0..<count).map { Float(ptr[$0]) * scale }
        }
        guard !slice.isEmpty else { continue }
        var sq: Float = 0
        vDSP_svesq(slice, 1, &sq, vDSP_Length(slice.count))
        channelSlices.append(slice)
        energies.append(sq)
      }
      return combineActiveChannels(channelSlices, energies: energies)
    }

    // Interleaved single buffer
    guard let first = abl.first, let mData = first.mData, first.mDataByteSize > 0 else { return [] }
    let channels = max(1, Int(first.mNumberChannels > 0 ? first.mNumberChannels : format.mChannelsPerFrame))
    if channels == 1 {
      if isFloat {
        let count = Int(first.mDataByteSize) / MemoryLayout<Float>.stride
        let ptr = mData.assumingMemoryBound(to: Float.self)
        return Array(UnsafeBufferPointer(start: ptr, count: count))
      } else {
        let count = Int(first.mDataByteSize) / MemoryLayout<Int16>.stride
        let ptr = mData.assumingMemoryBound(to: Int16.self)
        let scale: Float = 1.0 / 32768.0
        return (0..<count).map { Float(ptr[$0]) * scale }
      }
    }

    let sampleStride = isFloat ? MemoryLayout<Float>.stride : MemoryLayout<Int16>.stride
    let totalSamples = Int(first.mDataByteSize) / sampleStride
    let frames = totalSamples / channels
    guard frames > 0 else { return [] }

    var channelSlices = (0..<channels).map { _ in [Float](repeating: 0, count: frames) }
    if isFloat {
      let ptr = mData.assumingMemoryBound(to: Float.self)
      for f in 0..<frames {
        let base = f * channels
        for ch in 0..<channels {
          channelSlices[ch][f] = ptr[base + ch]
        }
      }
    } else {
      let ptr = mData.assumingMemoryBound(to: Int16.self)
      let scale: Float = 1.0 / 32768.0
      for f in 0..<frames {
        let base = f * channels
        for ch in 0..<channels {
          channelSlices[ch][f] = Float(ptr[base + ch]) * scale
        }
      }
    }
    var energies = [Float](repeating: 0, count: channels)
    for ch in 0..<channels {
      var sq: Float = 0
      vDSP_svesq(channelSlices[ch], 1, &sq, vDSP_Length(frames))
      energies[ch] = sq
    }
    return combineActiveChannels(channelSlices, energies: energies)
  }

  private static func combineActiveChannels(_ slices: [[Float]], energies: [Float]) -> [Float] {
    guard let first = slices.first else { return [] }
    if slices.count == 1 { return first }
    let frames = slices.map(\.count).min() ?? 0
    guard frames > 0 else { return [] }
    let peak = energies.max() ?? 0
    let active = (0..<slices.count).filter { energies[$0] > peak * 0.0025 }
    if active.isEmpty {
      return [Float](repeating: 0, count: frames)
    }
    if active.count == 1 {
      let ch = active[0]
      return slices[ch].count == frames ? slices[ch] : Array(slices[ch].prefix(frames))
    }
    var out = [Float](repeating: 0, count: frames)
    let scale = 1.0 / Float(active.count)
    for ch in active {
      var factor = scale
      vDSP_vsma(slices[ch], 1, &factor, out, 1, &out, 1, vDSP_Length(frames))
    }
    return out
  }

  // MARK: - CoreAudio Property Helpers

  /// Resolves CoreAudio process objects to exclude from the global tap: always excludes VibeMic
  /// itself, and when `excludeMusicApps` is enabled excludes all running music players + helpers.
  static func resolveExcludedProcesses(
    excludeMusicApps: Bool
  ) -> (objectIDs: [AudioObjectID], musicApps: [MusicAppExclusion.Rule]) {
    var excluded: [AudioObjectID] = []
    var seen: Set<AudioObjectID> = []
    if let selfID = selfAudioProcessObjectID() {
      excluded.append(selfID)
      seen.insert(selfID)
    }
    guard excludeMusicApps else { return (excluded, []) }

    var musicApps: [MusicAppExclusion.Rule] = []
    var seenRuleIDs: Set<String> = []
    for obj in allAudioProcessObjectIDs() {
      guard !seen.contains(obj) else { continue }
      let caBundle = processBundleID(for: obj) ?? ""
      let pid = processPID(for: obj)
      let runningApp = pid.flatMap { NSRunningApplication(processIdentifier: $0) }
      let appBundle = runningApp?.bundleIdentifier ?? ""
      let localizedName = runningApp?.localizedName ?? ""
      let parentBundle: String = {
        guard let pid, let ppid = MusicAppExclusion.parentPID(of: pid) else { return "" }
        return NSRunningApplication(processIdentifier: ppid)?.bundleIdentifier ?? ""
      }()

      let effectiveBundle = !caBundle.isEmpty ? caBundle : appBundle
      if let rule = MusicAppExclusion.match(
        bundleID: effectiveBundle, parentBundleID: parentBundle, localizedName: localizedName)
      {
        excluded.append(obj)
        seen.insert(obj)
        if seenRuleIDs.insert(rule.id).inserted {
          musicApps.append(rule)
        }
      }
    }
    return (excluded, musicApps)
  }

  private static func allAudioProcessObjectIDs() -> [AudioObjectID] {
    var addr = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyProcessObjectList,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(systemObject, &addr, 0, nil, &size) == noErr, size > 0
    else { return [] }
    let count = Int(size) / MemoryLayout<AudioObjectID>.stride
    var objects = [AudioObjectID](repeating: AudioObjectID(kAudioObjectUnknown), count: count)
    guard AudioObjectGetPropertyData(systemObject, &addr, 0, nil, &size, &objects) == noErr else {
      return []
    }
    return objects.filter { $0 != AudioObjectID(kAudioObjectUnknown) }
  }

  private static func processPID(for objectID: AudioObjectID) -> pid_t? {
    var addr = AudioObjectPropertyAddress(
      mSelector: kAudioProcessPropertyPID,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain)
    var pid: pid_t = 0
    var size = UInt32(MemoryLayout<pid_t>.size)
    guard AudioObjectGetPropertyData(objectID, &addr, 0, nil, &size, &pid) == noErr, pid > 0 else {
      return nil
    }
    return pid
  }

  private static func processBundleID(for objectID: AudioObjectID) -> String? {
    var addr = AudioObjectPropertyAddress(
      mSelector: kAudioProcessPropertyBundleID,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain)
    var value: Unmanaged<CFString>?
    var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    guard AudioObjectGetPropertyData(objectID, &addr, 0, nil, &size, &value) == noErr else {
      return nil
    }
    return value?.takeRetainedValue() as String?
  }

  fileprivate static func selfAudioProcessObjectID() -> AudioObjectID? {
    var pid = ProcessInfo.processInfo.processIdentifier
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain)
    var processObject = AudioObjectID(kAudioObjectUnknown)
    var size = UInt32(MemoryLayout<AudioObjectID>.size)
    let status = AudioObjectGetPropertyData(
      systemObject, &address,
      UInt32(MemoryLayout<pid_t>.size), &pid, &size, &processObject)
    guard status == noErr, processObject != AudioObjectID(kAudioObjectUnknown) else { return nil }
    return processObject
  }

  fileprivate static func tapUID(for tapID: AudioObjectID) -> String? {
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioTapPropertyUID,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain)
    var value: Unmanaged<CFString>?
    var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    guard AudioObjectGetPropertyData(tapID, &address, 0, nil, &size, &value) == noErr else {
      return nil
    }
    return value?.takeRetainedValue() as String?
  }

  fileprivate static func tapStreamFormat(for tapID: AudioObjectID) -> AudioStreamBasicDescription? {
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioTapPropertyFormat,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain)
    var asbd = AudioStreamBasicDescription()
    var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
    guard AudioObjectGetPropertyData(tapID, &address, 0, nil, &size, &asbd) == noErr else {
      return nil
    }
    return asbd
  }

  fileprivate static func streamFormat(
    for deviceID: AudioObjectID, scope: AudioObjectPropertyScope
  ) -> AudioStreamBasicDescription? {
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioDevicePropertyStreamFormat,
      mScope: scope,
      mElement: kAudioObjectPropertyElementMain)
    var asbd = AudioStreamBasicDescription()
    var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
    guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &asbd) == noErr else {
      return nil
    }
    return asbd
  }

  fileprivate static func defaultOutputDeviceID() -> AudioObjectID? {
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyDefaultOutputDevice,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain)
    var device = AudioObjectID(kAudioObjectUnknown)
    var size = UInt32(MemoryLayout<AudioObjectID>.size)
    guard AudioObjectGetPropertyData(systemObject, &address, 0, nil, &size, &device) == noErr,
      device != AudioObjectID(kAudioObjectUnknown)
    else { return nil }
    return device
  }

  fileprivate static func defaultOutputDeviceUID() -> String? {
    guard let dev = defaultOutputDeviceID() else { return nil }
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioDevicePropertyDeviceUID,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain)
    var value: Unmanaged<CFString>?
    var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    guard AudioObjectGetPropertyData(dev, &address, 0, nil, &size, &value) == noErr else {
      return nil
    }
    return value?.takeRetainedValue() as String?
  }

  private static func friendlyCoreAudioError(step: String, status: OSStatus) -> String {
    if status == kAudioHardwareNotRunningError || status == kAudioHardwareIllegalOperationError
      || status == kAudioHardwareUnspecifiedError
    {
      return "无法启动系统音频采集（请在系统设置 → 隐私与安全性 → 录屏与系统录音 → 仅限系统音频录制中允许 VibeMic，错误 \(status)）"
    }
    return "系统音频采集失败（\(step): \(status)）"
  }
}

/// Lightweight full-mix CoreAudio playback tap (excluding only VibeMic itself) that feeds the exact
/// loudspeaker waveform—including QQ Music, Spotify, and Apple Music—into `AcousticEchoCanceller`
/// so loudspeaker music bleeding into the DJI Mic can be subtracted in real time without ever being
/// recorded or transcribed as system audio.
nonisolated final class SpeakerReferenceTap: @unchecked Sendable {
  private let queue = DispatchQueue(label: "mic3.daily.speakerRef", qos: .utility)

  private var tapID: AudioObjectID = AudioObjectID(kAudioObjectUnknown)
  private var aggregateID: AudioObjectID = AudioObjectID(kAudioObjectUnknown)
  private var ioProcID: AudioDeviceIOProcID?
  private var converter: AVAudioConverter?
  private var running = false

  private var defaultOutputListener: AudioObjectPropertyListenerBlock?
  private var watchedOutputDeviceID: AudioObjectID = AudioObjectID(kAudioObjectUnknown)
  private var sampleRateListener: AudioObjectPropertyListenerBlock?
  private var rebuildWork: DispatchWorkItem?

  private static let systemObject = AudioObjectID(kAudioObjectSystemObject)
  private static let format16k = AVAudioFormat(
    commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!

  func start() {
    queue.async { [self] in
      guard !running else { return }
      do {
        try startTapLocked()
        running = true
        AcousticEchoGuard.shared.setSystemCaptureActive(true, source: "speakerRef")
        AcousticEchoCanceller.shared.setReferenceActive(true, source: "speakerRef")
        installListenersLocked()
      } catch {
        stopLocked()
      }
    }
  }

  func stop(completion: (@Sendable () -> Void)? = nil) {
    queue.async { [self] in
      stopLocked()
      completion?()
    }
  }

  private func startTapLocked() throws {
    tearDownLocked()

    let excluded: [AudioObjectID] = SystemAudioCapture.selfAudioProcessObjectID().map { [$0] } ?? []
    let tapDesc = CATapDescription(stereoGlobalTapButExcludeProcesses: excluded)
    tapDesc.name = "VibeMic Speaker AEC Reference"
    tapDesc.isPrivate = true
    tapDesc.muteBehavior = .unmuted

    var newTapID = AudioObjectID(kAudioObjectUnknown)
    guard AudioHardwareCreateProcessTap(tapDesc, &newTapID) == noErr,
      newTapID != AudioObjectID(kAudioObjectUnknown)
    else {
      throw NSError(domain: "VibeMic.SpeakerRef", code: 1)
    }
    tapID = newTapID

    let tapUID = SystemAudioCapture.tapUID(for: newTapID) ?? tapDesc.uuid.uuidString
    let aggUID = "io.github.dji-vibe-mic.speaker-ref.\(UUID().uuidString)"
    var newAggID = AudioObjectID(kAudioObjectUnknown)
    var status = createAggregateDevice(uid: aggUID, tapUID: tapUID, clockUID: nil, outID: &newAggID)
    if status != noErr || newAggID == AudioObjectID(kAudioObjectUnknown),
      let outUID = SystemAudioCapture.defaultOutputDeviceUID()
    {
      status = createAggregateDevice(uid: aggUID, tapUID: tapUID, clockUID: outUID, outID: &newAggID)
    }
    guard status == noErr, newAggID != AudioObjectID(kAudioObjectUnknown) else {
      tearDownLocked()
      throw NSError(domain: "VibeMic.SpeakerRef", code: Int(status))
    }
    aggregateID = newAggID

    let resolved =
      SystemAudioCapture.streamFormat(for: newAggID, scope: kAudioDevicePropertyScopeInput)
      ?? SystemAudioCapture.tapStreamFormat(for: newTapID)
    guard let asbd = resolved, asbd.mSampleRate > 0, asbd.mChannelsPerFrame > 0 else {
      tearDownLocked()
      throw NSError(domain: "VibeMic.SpeakerRef", code: 2)
    }

    let monoHw = AVAudioFormat(
      commonFormat: .pcmFormatFloat32, sampleRate: asbd.mSampleRate, channels: 1,
      interleaved: false)!
    converter = asbd.mSampleRate == 16_000 ? nil : AVAudioConverter(from: monoHw, to: Self.format16k)

    var procID: AudioDeviceIOProcID?
    let capturedFormat = asbd
    let ioStatus = AudioDeviceCreateIOProcIDWithBlock(&procID, newAggID, nil) {
      [weak self] _, inInputData, _, _, _ in
      guard let self else { return }
      let mono = SystemAudioCapture.extractMonoSamples(from: inInputData, format: capturedFormat)
      guard !mono.isEmpty else { return }
      let now = Date()
      let uptime = ProcessInfo.processInfo.systemUptime
      let rate = capturedFormat.mSampleRate
      self.queue.async {
        self.pushSamplesLocked(mono, sampleRate: rate, at: now, uptime: uptime)
      }
    }
    guard ioStatus == noErr, let procID else {
      tearDownLocked()
      throw NSError(domain: "VibeMic.SpeakerRef", code: Int(ioStatus))
    }
    ioProcID = procID

    let startStatus = AudioDeviceStart(newAggID, procID)
    guard startStatus == noErr else {
      tearDownLocked()
      throw NSError(domain: "VibeMic.SpeakerRef", code: Int(startStatus))
    }
  }

  private func pushSamplesLocked(
    _ mono: [Float], sampleRate: Double, at now: Date, uptime: Double
  ) {
    guard running, !mono.isEmpty else { return }
    let samples16k: [Float]
    if let converter {
      samples16k = VoiceActivityDetector.resampleTo16k(
        mono, fromRate: sampleRate, converter: converter, targetFormat: Self.format16k)
    } else {
      samples16k = mono
    }
    guard !samples16k.isEmpty else { return }
    AcousticEchoCanceller.shared.pushReferenceSamples(samples16k, endUptime: uptime)
    AcousticEchoGuard.shared.pushSystemSamples(samples16k, at: now)
  }

  private func createAggregateDevice(
    uid: String, tapUID: String, clockUID: String?, outID: inout AudioObjectID
  ) -> OSStatus {
    var desc: [String: Any] = [
      kAudioAggregateDeviceNameKey: "VibeMic Speaker AEC Reference",
      kAudioAggregateDeviceUIDKey: uid,
      kAudioAggregateDeviceIsPrivateKey: true,
      kAudioAggregateDeviceIsStackedKey: false,
      kAudioAggregateDeviceTapAutoStartKey: true,
      kAudioAggregateDeviceTapListKey: [
        [
          kAudioSubTapUIDKey: tapUID,
          kAudioSubTapDriftCompensationKey: true,
        ]
      ],
    ]
    if let clockUID { desc[kAudioAggregateDeviceClockDeviceKey] = clockUID }
    return AudioHardwareCreateAggregateDevice(desc as CFDictionary, &outID)
  }

  private func installListenersLocked() {
    removeListenersLocked()
    let outBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
      self?.queue.async { [weak self] in self?.scheduleRebuildLocked() }
    }
    defaultOutputListener = outBlock
    var outAddr = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyDefaultOutputDevice,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain)
    AudioObjectAddPropertyListenerBlock(Self.systemObject, &outAddr, queue, outBlock)
    attachSampleRateListenerLocked()
  }

  private func attachSampleRateListenerLocked() {
    detachSampleRateListenerLocked()
    guard let outDev = SystemAudioCapture.defaultOutputDeviceID() else { return }
    watchedOutputDeviceID = outDev
    let srBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
      self?.queue.async { [weak self] in self?.scheduleRebuildLocked() }
    }
    sampleRateListener = srBlock
    var srAddr = AudioObjectPropertyAddress(
      mSelector: kAudioDevicePropertyNominalSampleRate,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain)
    AudioObjectAddPropertyListenerBlock(outDev, &srAddr, queue, srBlock)
  }

  private func detachSampleRateListenerLocked() {
    if watchedOutputDeviceID != AudioObjectID(kAudioObjectUnknown), let block = sampleRateListener {
      var srAddr = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyNominalSampleRate,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
      AudioObjectRemovePropertyListenerBlock(watchedOutputDeviceID, &srAddr, queue, block)
    }
    watchedOutputDeviceID = AudioObjectID(kAudioObjectUnknown)
    sampleRateListener = nil
  }

  private func removeListenersLocked() {
    rebuildWork?.cancel()
    rebuildWork = nil
    if let block = defaultOutputListener {
      var outAddr = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultOutputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
      AudioObjectRemovePropertyListenerBlock(Self.systemObject, &outAddr, queue, block)
      defaultOutputListener = nil
    }
    detachSampleRateListenerLocked()
  }

  private func scheduleRebuildLocked() {
    guard running else { return }
    rebuildWork?.cancel()
    let work = DispatchWorkItem { [weak self] in
      guard let self, self.running else { return }
      do {
        try self.startTapLocked()
        self.attachSampleRateListenerLocked()
      } catch {
        self.stopLocked()
      }
    }
    rebuildWork = work
    queue.asyncAfter(deadline: .now() + 0.65, execute: work)
  }

  private func tearDownLocked() {
    if aggregateID != AudioObjectID(kAudioObjectUnknown), let proc = ioProcID {
      _ = AudioDeviceStop(aggregateID, proc)
      _ = AudioDeviceDestroyIOProcID(aggregateID, proc)
      ioProcID = nil
    }
    if aggregateID != AudioObjectID(kAudioObjectUnknown) {
      _ = AudioHardwareDestroyAggregateDevice(aggregateID)
      aggregateID = AudioObjectID(kAudioObjectUnknown)
    }
    if tapID != AudioObjectID(kAudioObjectUnknown) {
      _ = AudioHardwareDestroyProcessTap(tapID)
      tapID = AudioObjectID(kAudioObjectUnknown)
    }
    converter = nil
  }

  private func stopLocked() {
    let wasRunning = running
    running = false
    removeListenersLocked()
    tearDownLocked()
    if wasRunning {
      AcousticEchoGuard.shared.setSystemCaptureActive(false, source: "speakerRef")
      AcousticEchoCanceller.shared.setReferenceActive(false, source: "speakerRef")
    }
  }
}
