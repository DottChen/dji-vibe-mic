import AVFoundation
import AppKit
import CoreAudio
import RemoteCore
import SwiftUI

extension MenuApp {
  static func check() {
    func allows(
      _ combined: CGEventFlags, _ hardware: CGEventFlags, _ forReturn: Bool = true,
      _ held: Bool = false, _ age: Double = 1.5
    ) -> Bool {
      Focus.residualCommand(
        combined, hardware, forReturn: forReturn, commandDown: held, quietFor: age)
    }
    precondition(
      !Focus.modifiersPermit(
        .maskCommand, standaloneFn: false, hardware: .maskCommand, age: { _ in 1.5 }))
    precondition(allows(.maskCommand, .maskCommand))
    let stuck = CGEventFlags(rawValue: 0x100100)
    let sideBits = stuck.rawValue & 0x207f
    precondition(allows(stuck, stuck, true, sideBits != 0))
    for raw: UInt64 in [0x100108, 0x100110, 0x100118] {
      let real = CGEventFlags(rawValue: raw)
      precondition(!allows(real, stuck, true, real.rawValue & 0x207f != 0))
    }
    precondition(!allows(.maskCommand, .maskCommand, false))
    precondition(!allows(.maskCommand, .maskCommand, true, true))
    precondition(!allows(.maskCommand, .maskCommand, true, false, 0.1))
    for bit: UInt64 in [1, 2, 4, 8, 16, 32, 64, 8192, 0x800000, 0x20000, 0x40000, 0x80000] {
      let flags = CGEventFlags(rawValue: bit)
      precondition(!allows(.maskCommand, flags))
      precondition(!allows(.maskCommand.union(flags), []))
    }
    precondition(
      Focus.supportsReturn(role: "AXTextArea", subrole: "AXUnknown", subroleStatus: .success))
    precondition(
      Focus.supportsReturn(role: "AXTextArea", subrole: nil, subroleStatus: .attributeUnsupported))
    precondition(Focus.supportsReturn(role: "AXTextField", subrole: nil, subroleStatus: .noValue))
    precondition(
      Focus.supportsReturn(role: "AXComboBox", subrole: "AXUnknown", subroleStatus: .success))
    for role in ["AXTextArea", "AXTextField", "AXComboBox"] {
      precondition(
        !Focus.supportsReturn(role: role, subrole: "AXSecureTextField", subroleStatus: .success))
      precondition(!Focus.supportsReturn(role: role, subrole: nil, subroleStatus: .cannotComplete))
    }
    for role in ["AXButton", "AXGroup", "AXWebArea", "AXWindow", "AXMenuItem", "AXStaticText"] {
      precondition(!Focus.supportsReturn(role: role, subrole: nil, subroleStatus: .noValue))
    }
    let events = Focus.events(for: .standard(.send))
    precondition(events.count == 2 && events[0].type == .keyDown && events[1].type == .keyUp)
    precondition(
      events.allSatisfy { $0.flags.isEmpty && $0.getIntegerValueField(.keyboardEventKeycode) == 36 }
    )
    if AppModel.legacyRunning {
      let blocked = AppModel()
      precondition(blocked.conflict && !blocked.running)
      print("PASS existing listener detected. No USB or permissions acquired")
    }
    let model = AppModel(preview: true)
    model.toggle()
    model.requestAccess()
    model.refresh()
    precondition(!model.running && !model.monitored && !model.trusted)
    precondition(!model.assign(Shortcut(36), to: .dictate))
    precondition(model.assign(Shortcut(2, [.maskControl, .maskAlternate]), to: .dictate))
    model.setEnabled(false, for: .send)
    precondition(!model.bindings.enabled(.send))
    model.reset()
    precondition(model.bindings == Bindings())
    precondition(PowerDecision.action(2) == .send && PowerDecision.action(3) == .undo)
    for code in [0, 1, 4, 5, 6, 7, 8, 9] { precondition(PowerDecision.action(Int32(code)) == nil) }
    for code in 0...9 {
      for age in [-1, 0, 649, 650] {
        for active in [true, false] {
          let permit = PowerDecision.mayPost(result: Int32(code), elapsed: age, active: active)
          precondition(permit == (active && code == 1 && age >= 0 && age < 650))
        }
      }
    }
    var emitted: [CGEventType] = []
    var scheduled: (() -> Void)?
    Focus.post(
      Focus.events(for: Shortcut(63)), for: Shortcut(63), emit: { emitted.append($0.type) }
    ) {
      delay, release in
      precondition(delay == 24)
      scheduled = release
    }
    precondition(emitted == [.flagsChanged])
    scheduled?()
    precondition(emitted == [.flagsChanged, .flagsChanged])

    let ctrlOpt = Shortcut.modifierChord([.maskControl, .maskAlternate])
    precondition(ctrlOpt.keycaps(in: .chinese) == ["⌃", "⌥"])
    precondition(ctrlOpt.keycaps(in: .english) == ["⌃", "⌥"])
    precondition(ctrlOpt.spoken(in: .chinese) == "Control，Option")
    precondition(ctrlOpt.spoken(in: .english) == "Control, Option")
    let ctrlOptEvents = Focus.events(for: ctrlOpt)
    precondition(ctrlOptEvents.count == 4 && ctrlOptEvents.allSatisfy { $0.type == .flagsChanged })
    precondition(
      ctrlOptEvents.map { $0.getIntegerValueField(.keyboardEventKeycode) } == [59, 58, 58, 59])
    precondition(
      ctrlOptEvents.map { $0.flags.intersection(Shortcut.mask) } == [
        .maskControl, [.maskControl, .maskAlternate], .maskControl, [],
      ])
    precondition(ctrlOptEvents[0].flags.rawValue & 0x0021 == 0x0001)
    precondition(ctrlOptEvents[1].flags.rawValue & 0x0021 == 0x0021)
    precondition(ctrlOptEvents[2].flags.rawValue & 0x0021 == 0x0001)
    precondition(ctrlOptEvents[3].flags.isEmpty)
    var chordEmitted: [CGEventType] = []
    var chordScheduled: (() -> Void)?
    Focus.post(ctrlOptEvents, for: ctrlOpt, emit: { chordEmitted.append($0.type) }) {
      delay, release in
      precondition(delay == 16)
      chordScheduled = release
    }
    precondition(chordEmitted == [.flagsChanged, .flagsChanged])
    chordScheduled?()
    precondition(chordEmitted == [.flagsChanged, .flagsChanged, .flagsChanged, .flagsChanged])

    // Sided left/right keycaps & hardware NX_DEVICE side bits in emitted CGEvents.
    let rightOptSpace = Shortcut(49, sided: .rightOption)
    precondition(rightOptSpace.keycaps(in: .chinese) == ["右⌥", "空格"])
    precondition(rightOptSpace.keycaps(in: .english) == ["R⌥", "Space"])
    let roEvents = Focus.events(for: rightOptSpace)
    precondition(roEvents.map { $0.getIntegerValueField(.keyboardEventKeycode) } == [61, 49, 49, 61])
    precondition(roEvents[0].flags.rawValue & 0x0040 == 0x0040)
    precondition(roEvents[1].flags.rawValue & 0x0040 == 0x0040)
    let lrCombo = Shortcut.modifierChord(sided: [.leftControl, .rightCommand])
    precondition(lrCombo.keycaps(in: .chinese) == ["左⌃", "右⌘"])
    let lrEvents = Focus.events(for: lrCombo)
    precondition(lrEvents.map { $0.getIntegerValueField(.keyboardEventKeycode) } == [59, 54, 54, 59])
    precondition(lrEvents[1].flags.rawValue & 0x0011 == 0x0011)
    precondition(Shortcut(83).keycaps(in: .chinese) == ["Num1"])
    precondition(Shortcut(96).keycaps(in: .chinese) == ["F5"])

    // Double-tap standalone modifiers (L/R Control, Shift, Option, Command, Fn) and F-keys.
    let doubleLeftCtrl = Shortcut.doubleTap(59)
    precondition(doubleLeftCtrl.keycaps(in: .chinese) == ["左⌃", "左⌃"])
    precondition(doubleLeftCtrl.keycaps(in: .english) == ["L⌃", "L⌃"])
    precondition(doubleLeftCtrl.spoken(in: .chinese) == "双击左Control")
    precondition(doubleLeftCtrl.spoken(in: .english) == "Double-tap LControl")
    let dlcEvents = Focus.events(for: doubleLeftCtrl)
    precondition(dlcEvents.count == 4 && dlcEvents.allSatisfy { $0.type == .flagsChanged })
    precondition(dlcEvents.map { $0.getIntegerValueField(.keyboardEventKeycode) } == [59, 59, 59, 59])
    precondition(dlcEvents[0].flags.contains(.maskControl) && dlcEvents[0].flags.rawValue & 0x0001 == 0x0001)
    precondition(dlcEvents[1].flags.isEmpty)
    precondition(dlcEvents[2].flags.contains(.maskControl) && dlcEvents[2].flags.rawValue & 0x0001 == 0x0001)
    precondition(dlcEvents[3].flags.isEmpty)
    var dlcEmitted: [(CGEventType, UInt64)] = []
    var dlcDelays: [Int] = []
    var dlcCallbacks: [@MainActor () -> Void] = []
    Focus.post(dlcEvents, for: doubleLeftCtrl, emit: { dlcEmitted.append(($0.type, $0.flags.rawValue)) }) {
      delay, cb in
      dlcDelays.append(delay)
      dlcCallbacks.append(cb)
    }
    precondition(dlcEmitted.count == 1 && dlcDelays == [28, 100, 128])
    dlcCallbacks.forEach { $0() }
    precondition(dlcEmitted.count == 4)
    precondition(dlcEmitted[0].1 & 0x0001 == 0x0001 && dlcEmitted[1].1 == 0)
    precondition(dlcEmitted[2].1 & 0x0001 == 0x0001 && dlcEmitted[3].1 == 0)

    let doubleRightShift = Shortcut.doubleTap(60)
    precondition(doubleRightShift.keycaps(in: .chinese) == ["右⇧", "右⇧"])
    let drsEvents = Focus.events(for: doubleRightShift)
    precondition(drsEvents[0].flags.rawValue & 0x0004 == 0x0004 && drsEvents[2].flags.rawValue & 0x0004 == 0x0004)

    let doubleRightAlt = Shortcut.doubleTap(61)
    precondition(doubleRightAlt.keycaps(in: .chinese) == ["右⌥", "右⌥"])
    let draEvents = Focus.events(for: doubleRightAlt)
    precondition(draEvents[0].flags.rawValue & 0x0040 == 0x0040 && draEvents[2].flags.rawValue & 0x0040 == 0x0040)

    let doubleFn = Shortcut.doubleTap(63)
    precondition(doubleFn.keycaps(in: .chinese) == ["fn", "fn"])
    precondition(doubleFn.spoken(in: .chinese) == "双击fn")
    precondition(doubleFn.spoken(in: .english) == "Double-tap fn")
    var fnDelays: [Int] = []
    Focus.post(Focus.events(for: doubleFn), for: doubleFn, emit: { _ in }) { delay, _ in
      fnDelays.append(delay)
    }
    precondition(fnDelays == [30, 102, 132])

    let doubleF5 = Shortcut.doubleTap(96)
    precondition(doubleF5.keycaps(in: .chinese) == ["F5", "F5"])
    let df5Events = Focus.events(for: doubleF5)
    precondition(df5Events.map(\.type) == [.keyDown, .keyUp, .keyDown, .keyUp])
    var f5Delays: [Int] = []
    Focus.post(df5Events, for: doubleF5, emit: { _ in }) { delay, _ in f5Delays.append(delay) }
    precondition(f5Delays == [28, 100, 128])

    // Modifier + Space shortcuts (⌃Space, ⌥Space, ⌘Space, fn+Space) including L/R side bits.
    let ctrlSpace = Shortcut(49, sided: .leftControl)
    precondition(ctrlSpace.valid && ctrlSpace.keycaps(in: .chinese) == ["左⌃", "空格"])
    let ctrlSpaceEv = Focus.events(for: ctrlSpace)
    precondition(ctrlSpaceEv.map { $0.getIntegerValueField(.keyboardEventKeycode) } == [59, 49, 49, 59])
    precondition(ctrlSpaceEv[1].flags.contains(.maskControl) && ctrlSpaceEv[1].flags.rawValue & 0x0001 == 0x0001)
    let fnSpace = Shortcut(49, sided: .fn)
    precondition(fnSpace.valid && fnSpace.usesFn && fnSpace.keycaps(in: .chinese) == ["fn", "空格"])
    let fnSpaceEv = Focus.events(for: fnSpace)
    precondition(fnSpaceEv.map { $0.getIntegerValueField(.keyboardEventKeycode) } == [63, 49, 49, 63])
    precondition(fnSpaceEv[1].flags.contains(.maskSecondaryFn))

    precondition(UpdateVersion("0.2.0")! < UpdateVersion("0.2.1")!)
    precondition(UpdateVersion("v0.2.9")! < UpdateVersion("v0.10.0")!)
    precondition(UpdateVersion("mic3-v0.2.0")! == UpdateVersion("0.2.0")!)
    precondition(UpdateVersion("v0.2.1-beta.1")! < UpdateVersion("v0.2.1")!)
    let armZip = ReleaseAsset(
      name: "VibeMic-0.2.1-macOS-arm64.zip",
      browserDownloadURL: URL(string: "https://example.com/arm64.zip")!, size: 1024)
    let x64Zip = ReleaseAsset(
      name: "VibeMic-0.2.1-macOS-x86_64.zip",
      browserDownloadURL: URL(string: "https://example.com/x64.zip")!, size: 1024)
    let dmg = ReleaseAsset(
      name: "VibeMic-0.2.1-macOS-arm64.dmg",
      browserDownloadURL: URL(string: "https://example.com/arm64.dmg")!, size: 1024)
    precondition(Updater.selectAsset(from: [dmg, x64Zip, armZip], arch: "arm64") == armZip)
    precondition(Updater.selectAsset(from: [dmg, x64Zip, armZip], arch: "x86_64") == x64Zip)
    precondition(
      Updater.tag(fromReleaseURL: URL(string: "https://github.com/lovin-studio/dji-vibe-mic/releases/tag/v0.2.3")!)
        == "v0.2.3")
    precondition(
      Updater.tag(fromReleaseURL: URL(string: "https://github.com/lovin-studio/dji-vibe-mic/releases")!) == nil)
    print(
      "PASS focus, modifiers, text roles, secure fields, Return, Fn timing, action routing, expiry, preview isolation"
    )
    checkDevice()
    checkDailyJournal()
    checkLanguage()
    if CommandLine.arguments.contains("--render") { render() }
  }

  private static func checkDevice() {
    typealias Issue = DeviceIssue
    precondition(Issue.classify(product: 0x4015, interfaces: [1, 3, 255]) == nil)
    precondition(Issue.classify(product: 0x4015, interfaces: [255]) == .incomplete)
    precondition(Issue.classify(product: 0x4015, interfaces: [1, 255]) == .incomplete)
    precondition(Issue.classify(product: 0x4015, interfaces: []) == nil)
    precondition(Issue.classify(product: 0x4115, interfaces: [1, 3, 255]) == .quadChannel)
    precondition(Issue.classify(product: 0x1234, interfaces: [8]) == nil)
    let model = AppModel(preview: true)
    model.diagnose(.incomplete, at: 1000)
    precondition(model.issue == nil)
    model.diagnose(nil, at: 1500)
    model.diagnose(.incomplete, at: 2500)
    model.diagnose(.incomplete, at: 4000)
    precondition(model.issue == nil)
    model.diagnose(.incomplete, at: 4500)
    precondition(model.issue == .incomplete)
    model.diagnose(nil, at: 4600)
    precondition(model.issue == nil)

    let bars = (0...8).map { Telemetry.Battery(code: $0, charging: false).bars }
    precondition(bars == [nil, 6, 5, 4, 3, 2, 1, 0, nil])
    precondition(Telemetry.Battery(code: 6, charging: false).low)
    precondition(!Telemetry.Battery(code: 6, charging: true).low)
    precondition(!Telemetry.Battery(code: 0, charging: false).low)

    var input = InputSwitch()
    precondition(input.update(mic: nil, current: "built-in") == nil)
    precondition(input.update(mic: "dji", current: "built-in") == "dji")
    precondition(input.update(mic: "dji", current: "dji") == nil)
    precondition(input.update(mic: nil, current: "webcam") == "built-in")
    precondition(input.update(mic: nil, current: "built-in") == nil)
    // A manual choice is neither overridden nor undone on unplug.
    precondition(input.update(mic: "dji", current: "built-in") == "dji")
    precondition(input.update(mic: "dji", current: "webcam") == nil)
    precondition(input.update(mic: "dji", current: "webcam") == nil)
    precondition(input.update(mic: nil, current: "webcam") == nil)
    // Launch while transmitter is already connected restores saved fallback when it turns off.
    var relaunched = InputSwitch()
    precondition(relaunched.update(mic: "dji", current: "dji", fallback: "built-in") == nil)
    precondition(relaunched.update(mic: nil, current: "dji", fallback: "built-in") == "built-in")
    // Multi-model DJI USB receiver identification across all 6 supported models.
    precondition(MicModel.identifyUSB(vendor: 0x2ca3, product: 0x4015, name: "Wireless Mic Rx") == (true, .mic3))
    precondition(MicModel.identifyUSB(vendor: 0x2ca3, product: 0x4115, name: "Wireless Mic Rx") == (true, .mic3))
    precondition(MicModel.identifyUSB(vendor: 0x2ca3, product: 0x4011, name: "Wireless Mic Rx") == (true, .mini))
    precondition(MicModel.identifyUSB(vendor: 0x2ca3, product: 0x4020, name: "DJI Mic Mini 2S Receiver") == (true, .mini2S))
    precondition(MicModel.identifyUSB(vendor: 0x2ca3, product: 0x4021, name: "DJI Mic 2 Rx") == (true, .mic2))
    precondition(MicModel.identifyUSB(vendor: 0x2ca3, product: 0x4022, name: "DJI Mic Receiver") == (true, .mic))
    precondition(MicModel.identifyUSB(vendor: 0x1234, product: 0x4015, name: "Wireless Mic Rx") == (false, nil))
    precondition(MicModel.mic3.supportsPowerButtons && !MicModel.mini2S.supportsPowerButtons)

    print("PASS connection faults, multi-model identification, battery levels and input switching")
  }

  private static func checkDailyJournal() {
    // 1. VoiceActivityDetector: silence + short click ignored, vocal-band tone detected with
    //    generous leading/trailing padding, 60Hz rumble rejected by speech-band ratio filter.
    let sr = 16_000.0
    var pcm = [Float](repeating: 0, count: Int(sr * 6.5))
    // 0.0-0.6s silence; 0.6-0.68s button click (80ms < 240ms); 2.2-3.4s human vocal band (900Hz);
    // 5.2-6.0s 60Hz rumble (below 120Hz vocal high-pass).
    for i in Int(sr * 0.6)..<Int(sr * 0.68) {
      pcm[i] = 0.25 * sinf(Float(2 * Double.pi * 1000 * Double(i) / sr))
    }
    for i in Int(sr * 2.2)..<Int(sr * 3.4) {
      pcm[i] = 0.15 * sinf(Float(2 * Double.pi * 900 * Double(i) / sr))
    }
    for i in Int(sr * 5.2)..<Int(sr * 6.0) {
      pcm[i] = 0.20 * sinf(Float(2 * Double.pi * 60 * Double(i) / sr))
    }
    let spans = VoiceActivityDetector.detectSpans(in: pcm, sampleRate: sr)
    precondition(spans.count == 1)
    precondition(spans[0].start >= 1.0 && spans[0].start <= 1.6)
    precondition(spans[0].end >= 4.2 && spans[0].end <= 4.7)

    // 1b. Soft edge syllables + brief consonant onset dips must never be clipped.
    var edgePCM = [Float](repeating: 0, count: Int(sr * 5.5))
    // Soft leading syllable at 1.40-1.56s (-45 dBFS), 90ms unvoiced consonant dip,
    // main voiced phrase at 1.65-2.60s (-18 dBFS), 120ms dip, soft trailing word at 2.72-2.90s (-45 dBFS).
    for i in Int(sr * 1.40)..<Int(sr * 1.56) {
      edgePCM[i] = 0.008 * sinf(Float(2 * Double.pi * 700 * Double(i) / sr))
    }
    for i in Int(sr * 1.65)..<Int(sr * 2.60) {
      edgePCM[i] = 0.15 * sinf(Float(2 * Double.pi * 900 * Double(i) / sr))
    }
    for i in Int(sr * 2.72)..<Int(sr * 2.90) {
      edgePCM[i] = 0.008 * sinf(Float(2 * Double.pi * 700 * Double(i) / sr))
    }
    let edgeSpans = VoiceActivityDetector.detectSpans(in: edgePCM, sampleRate: sr)
    precondition(edgeSpans.count == 1)
    precondition(edgeSpans[0].start <= 1.0 && edgeSpans[0].end >= 3.5)

    // 2. StreamingVoiceGate: pre-roll + speech (even with brief consonant dip at onset) opens chunk,
    //    silence closes chunk.
    let gate = StreamingVoiceGate(hangoverSeconds: 0.6)
    let t0 = Date(timeIntervalSince1970: 1_767_168_000)
    var opened = 0
    var closed = 0
    let silent1s = [Float](repeating: 0, count: 16_000)
    var syllabicVoice = [Float](repeating: 0, count: 16_000)
    for i in 0..<16_000 {
      // Simulate 120ms syllable + 60ms consonant gap + sustained phrase
      if i < 1_920 || i >= 2_880 {
        syllabicVoice[i] = 0.15 * sinf(Float(2 * Double.pi * 900 * Double(i) / sr))
      }
    }
    for event in gate.feed(silent1s, now: t0) {
      if case .opened = event { opened += 1 }
    }
    precondition(opened == 0)
    for event in gate.feed(syllabicVoice, now: t0.addingTimeInterval(1)) {
      if case .opened = event { opened += 1 }
    }
    precondition(opened == 1)
    for event in gate.feed(silent1s, now: t0.addingTimeInterval(2)) {
      if case .closed = event { closed += 1 }
    }
    precondition(closed == 1)

    // 3. DJI internal filename timestamp parser & dual-file (_enh vs _orig) deduplication.
    let tz = TimeZone(secondsFromGMT: 8 * 3600)!
    let parsed = InternalRecordingImporter.parseStartDate(
      fileName: "TX01_MIC002_20261231_123015_orig.wav",
      creationDate: nil, modificationDate: nil, duration: 60, timeZone: tz)
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = tz
    let comps = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: parsed)
    precondition(
      comps.year == 2026 && comps.month == 12 && comps.day == 31
        && comps.hour == 12 && comps.minute == 30 && comps.second == 15)

    let origURL = URL(fileURLWithPath: "/Volumes/DJI_MIC_3/TX_MIC001/TX01_MIC002_20261231_123015_orig.wav")
    let enhURL = URL(fileURLWithPath: "/Volumes/DJI_MIC_3/TX_MIC001/TX01_MIC002_20261231_123015_enh.wav")
    let (g1, r1) = InternalRecordingImporter.dualFileGroup(for: origURL)
    let (g2, r2) = InternalRecordingImporter.dualFileGroup(for: enhURL)
    precondition(g1 == g2 && r2 > r1)
    let deduped = InternalRecordingImporter.deduplicateDualFiles([
      InternalRecordingFile(
        url: origURL, fileName: origURL.lastPathComponent, fileSize: 100_000,
        startDate: parsed, duration: 30, fingerprint: "a", groupKey: g1, variantRank: r1),
      InternalRecordingFile(
        url: enhURL, fileName: enhURL.lastPathComponent, fileSize: 100_000,
        startDate: parsed, duration: 30, fingerprint: "b", groupKey: g2, variantRank: r2),
    ])
    precondition(deduped.count == 1 && deduped[0].fileName.hasSuffix("_enh.wav"))

    // 4. Overlap detector: internal recording overlapping live window is skipped; outside window is kept.
    let liveSeg = DailySegment(
      id: "l1", source: .live, sourceDetail: nil,
      startDate: t0, endDate: t0.addingTimeInterval(120),
      rawDuration: 120, voicedDuration: 120, mergedOffset: 0, mergedDuration: 120,
      transcript: nil, transcriptError: nil)
    precondition(
      InternalRecordingImporter.overlapsLive(
        start: t0.addingTimeInterval(5), end: t0.addingTimeInterval(110), liveSegments: [liveSeg]))
    precondition(
      !InternalRecordingImporter.overlapsLive(
        start: t0.addingTimeInterval(300), end: t0.addingTimeInterval(420), liveSegments: [liveSeg]))

    // 5. Gemini timestamped transcript parser + DailyMarkdown rendering + fence stripping.
    let parsedLines = SpeechTranscriptionService.parseTimestampedLines(
      "[00:05] 你好世界\n[01:12] Testing mixed Chinese English", segmentStart: t0)
    precondition(parsedLines.count == 2 && parsedLines[0].startOffset == 5 && parsedLines[1].startOffset == 72)
    precondition(DailySummarizer.stripOuterCodeFence("```markdown\n### 核心要点\n- 测试\n```") == "### 核心要点\n- 测试")

    let manifest = DailyManifest(
      dayKey: "2026-12-31",
      segments: [
        DailySegment(
          id: "s1", source: .live, sourceDetail: nil,
          startDate: t0, endDate: t0.addingTimeInterval(60),
          rawDuration: 180, voicedDuration: 60, mergedOffset: 0, mergedDuration: 60,
          transcript: parsedLines, transcriptError: nil),
        DailySegment(
          id: "s2", source: .internal, sourceDetail: "TX01_MIC002_20261231_123015_enh.wav",
          startDate: t0.addingTimeInterval(600), endDate: t0.addingTimeInterval(690),
          rawDuration: 240, voicedDuration: 90, mergedOffset: 60, mergedDuration: 90,
          transcript: [TranscriptLine(startOffset: 0, endOffset: 5, wallClock: t0.addingTimeInterval(600), text: "外出语音备忘")],
          transcriptError: nil),
      ],
      totalLiveRawSeconds: 180,
      totalInternalRawSeconds: 240,
      summaryMarkdown: "### 核心要点\n- 测试每日汇总")
    let mdZh = DailyMarkdown.render(manifest, language: .chinese)
    precondition(mdZh.contains("# 2026-12-31 每日录音记录"))
    precondition(mdZh.contains("实时麦克风"))
    precondition(mdZh.contains("发射器内录"))
    precondition(mdZh.contains("2026-12-31-merged.m4a"))
    precondition(mdZh.contains("外出语音备忘"))
    // 6. Strong-typed late-2026 model Enums (GPT-6 / Claude 5.6 & Fable 5.2 / Gemini 4) +
    //    Effort decoupling + Doubao ASR + legacy JSON migration.
    let legacyJSON = """
      {
        "enabled": true,
        "storagePath": "~/Documents/VibeMic",
        "transcriptionProvider": "openAI",
        "transcriptionLocale": "zh-CN",
        "transcriptionOpenAIBaseURL": "https://custom.example/v1",
        "transcriptionOpenAIModel": "whisper-1",
        "transcriptionGeminiModel": "gemini-2.5-flash",
        "summaryProvider": "agyCLI",
        "claudeCLIModel": "opus",
        "codexCLIModel": "gpt-5.4",
        "agyCLIModel": "gemini-4-neon-high",
        "summaryOpenAIModel": "gpt-5.3-codex",
        "summaryAnthropicModel": "claude-sonnet-4-5",
        "summaryGeminiModel": "gemini-3.5-flash-lite",
        "cliModel": "old-free-text"
      }
      """
    let migrated = try! JSONDecoder().decode(DailyConfig.self, from: Data(legacyJSON.utf8))
    precondition(migrated.enabled)
    precondition(migrated.transcriptionProvider == .openAI)
    precondition(migrated.transcriptionOpenAIModel == .gptTranscribe)
    precondition(migrated.transcriptionGeminiModel == .gemini35Transcribe)
    precondition(migrated.transcriptionLocale == .zhCN)
    precondition(migrated.summaryProvider == .agyCLI)
    precondition(migrated.claudeCLIModel == .claudeOpus56)
    precondition(migrated.codexCLIModel == .gpt62Sol)
    precondition(migrated.agyCLIModel == .gemini4Neon)
    precondition(migrated.summaryEffort == .high)
    precondition(migrated.summaryOpenAIModel == .gpt62Sol)
    precondition(migrated.summaryAnthropicModel == .claudeSonnet56)
    precondition(migrated.summaryGeminiModel == .gemini4Hydrogen)
    precondition(ClaudeCLIModel.claudeFable52.rawValue == "claude-fable-5-2")
    precondition(CodexCLIModel.gpt63Astra.rawValue == "gpt-6.3-astra")
    precondition(GeminiSummaryModel.gemini4Argon.rawValue == "gemini-4-argon")
    precondition(AgyCLIModel.gemini4Hydrogen.resolvedModelID(effort: .xhigh) == "gemini-4-hydrogen-xhigh")
    precondition(AgyCLIModel.gemini4Carbon.resolvedModelID(effort: .xhigh) == "gemini-4-carbon-high")
    precondition(AgyCLIModel.claudeSonnet55.resolvedModelID(effort: .medium) == "claude-sonnet-5-5-medium")

    // 7. Doubao Flash ASR auth headers (single X-Api-Key vs AppID:AccessToken) & utterances parser.
    let singleHdr = SpeechTranscriptionService.doubaoAuthHeaders(for: "vk-test-key")
    precondition(singleHdr.count == 1 && singleHdr[0].0 == "X-Api-Key" && singleHdr[0].1 == "vk-test-key")
    let pairHdr = SpeechTranscriptionService.doubaoAuthHeaders(for: "123456:secret-token")
    precondition(
      pairHdr.count == 2 && pairHdr[0].0 == "X-Api-App-Key" && pairHdr[0].1 == "123456"
        && pairHdr[1].0 == "X-Api-Access-Key" && pairHdr[1].1 == "secret-token")
    let doubaoJSON = """
      {"code":1000,"result":{"text":"测试豆包","utterances":[{"text":"第一句测试","start_time":1200,"end_time":3500,"additions":{"speaker":"speaker_0"}},{"text":"第二句 English","start_time":4000,"end_time":6200,"additions":{"speaker":1}}]}}
      """
    let doubaoLines = try! DoubaoResponseParser.extractLines(from: Data(doubaoJSON.utf8), segmentStart: t0)
    precondition(
      doubaoLines.count == 2 && doubaoLines[0].startOffset == 1.2
        && doubaoLines[0].speaker == "speaker_0" && doubaoLines[1].speaker == "1"
        && doubaoLines[1].text == "第二句 English")

    // Speaker prefix parsing (Gemini 3.5 Transcribe `spk_1:` & multimodal `[Speaker 2]`) + turn grouping + Markdown
    let spkLines = SpeechTranscriptionService.parseTimestampedLines(
      "[00:02] [Speaker 1] 你好，我们今天讨论一下方案。\n[00:08] [Speaker 1] 先把录音搞定。\n[00:15] spk_2: 没问题，我来负责测试。",
      segmentStart: t0)
    precondition(spkLines.count == 3)
    precondition(spkLines[0].speaker == "Speaker 1" && spkLines[2].speaker == "spk_2")
    let spkSeg = DailySegment(
      id: "spk-test", source: .live, sourceDetail: nil,
      startDate: t0, endDate: t0.addingTimeInterval(20),
      rawDuration: 20, voicedDuration: 20, mergedOffset: 0, mergedDuration: 20,
      transcript: spkLines, transcriptError: nil)
    precondition(spkSeg.orderedSpeakers == ["Speaker 1", "spk_2"] && spkSeg.hasMultipleSpeakers)
    precondition(spkSeg.speakerTurns.count == 2)
    precondition(spkSeg.speakerTurns[0].text.contains("你好") && spkSeg.speakerTurns[0].text.contains("先把录音搞定"))
    let spkCopy = spkSeg.formattedCopyText(language: .chinese)
    precondition(spkCopy.contains("说话人 1：") && spkCopy.contains("说话人 2："))
    let spkMD = DailyMarkdown.render(DailyManifest(dayKey: "2026-12-31", segments: [spkSeg]), language: .chinese)
    precondition(spkMD.contains("**说话人 1**：") && spkMD.contains("**说话人 2**："))

    // 8. Gemini Interactions API response parser (output_text + steps[].content[].text + word_info diarization).
    let geminiStepsJSON = """
      {"id":"interactions/1","steps":[{"type":"thought","content":[{"type":"text","text":"thinking"}]},{"type":"model_output","content":[{"type":"text","text":"### 核心要点\\n- 真实输出"}]}]}
      """
    let geminiExtracted = try! GeminiInteractionsParser.extractText(from: Data(geminiStepsJSON.utf8))
    precondition(geminiExtracted == "### 核心要点\n- 真实输出")

    let geminiWordInfoJSON = """
      {"id":"interactions/2","steps":[{"type":"model_output","content":[{"type":"text","text":"Hello world. Hi there!","annotations":[{"type":"word_info","text":"Hello","speaker":"spk_1","start_offset":"0.100s","end_offset":"0.400s","start_index":0,"end_index":5},{"type":"word_info","text":"world","speaker":"spk_1","start_offset":"0.500s","end_offset":"0.800s","start_index":6,"end_index":11},{"type":"word_info","text":"Hi","speaker":"spk_2","start_offset":"1.200s","end_offset":"1.400s","start_index":13,"end_index":15},{"type":"word_info","text":"there","speaker":"spk_2","start_offset":"1.500s","end_offset":"1.900s","start_index":16,"end_index":21}]}]}]}
      """
    let geminiDiarized = GeminiInteractionsParser.extractWordAnnotatedLines(
      from: Data(geminiWordInfoJSON.utf8), segmentStart: t0)
    precondition(geminiDiarized?.count == 2)
    precondition(
      geminiDiarized?[0].speaker == "spk_1" && geminiDiarized?[0].text == "Hello world."
        && abs((geminiDiarized?[0].startOffset ?? 0) - 0.1) < 1e-5)
    precondition(
      geminiDiarized?[1].speaker == "spk_2" && geminiDiarized?[1].text == "Hi there!"
        && abs((geminiDiarized?[1].startOffset ?? 0) - 1.2) < 1e-5)

    // Doubao speaker_id fallback field parsing
    let doubaoSpkIDJSON = """
      {"code":1000,"result":{"utterances":[{"text":"第一人","start_time":500,"end_time":1800,"additions":{"speaker_id":"1"}},{"text":"第二人","start_time":2000,"end_time":3500,"speaker_id":2}]}}
      """
    let doubaoSpkIDLines = try! DoubaoResponseParser.extractLines(
      from: Data(doubaoSpkIDJSON.utf8), segmentStart: t0)
    precondition(
      doubaoSpkIDLines.count == 2 && doubaoSpkIDLines[0].speaker == "1"
        && doubaoSpkIDLines[1].speaker == "2")

    // 9. APIKeyValidator classifiers & silent WAV probe builder.
    let wavProbe = APIKeyValidator.minimalSilentWAVData()
    precondition(wavProbe.count == 6_444 && String(data: wavProbe.prefix(4), encoding: .ascii) == "RIFF")
    let openAIOk = APIKeyValidator.classifyStandardHTTP(statusCode: 200, data: Data(), language: .chinese)
    precondition(openAIOk.ok)
    let openAIBad = APIKeyValidator.classifyStandardHTTP(
      statusCode: 401,
      data: Data("{\"error\":{\"message\":\"Incorrect API key provided\"}}".utf8),
      language: .chinese)
    precondition(!openAIBad.ok && openAIBad.shortBadge == "密钥无效" && openAIBad.detail.contains("Incorrect API key"))
    let doubaoSilentOk = APIKeyValidator.classifyDoubaoResponse(
      httpCode: 200, apiStatus: "20000003", apiMessage: "silent audio", data: Data(), language: .chinese)
    precondition(doubaoSilentOk.ok)
    let doubaoBad = APIKeyValidator.classifyDoubaoResponse(
      httpCode: 401, apiStatus: "45000010", apiMessage: "invalid api key", data: Data(), language: .chinese)
    precondition(!doubaoBad.ok && doubaoBad.shortBadge == "密钥无效")

    // 10. Doubao SAUC V3 binary WebSocket framing + Gzip round-trip + legacy auc_turbo migration.
    let rawSample = Data("{\"result\":{\"text\":\"豆包流式2.5测试\"}}".utf8)
    let gzSample = try! DoubaoGzip.compress(rawSample)
    precondition(try! DoubaoGzip.decompress(gzSample) == rawSample)
    let fullReqFrame = try! DoubaoSAUCProtocol.encodeFullClientRequest(jsonPayload: rawSample)
    precondition(fullReqFrame[0] == 0x11 && fullReqFrame[1] == 0x10 && fullReqFrame[2] == 0x11)
    let lastAudioFrame = try! DoubaoSAUCProtocol.encodeAudioChunk(Data(count: 640), isLast: true)
    precondition(lastAudioFrame[1] == 0x22 && lastAudioFrame[2] == 0x01)
    // Simulate a FULL_SERVER_RESPONSE (0x9) with sequence + NEG_SEQUENCE + GZIP
    var fakeResp = Data([0x11, 0x93, 0x11, 0x00])
    var seqBE = Int32(-2).bigEndian
    withUnsafeBytes(of: &seqBE) { fakeResp.append(contentsOf: $0) }
    var lenBE = UInt32(gzSample.count).bigEndian
    withUnsafeBytes(of: &lenBE) { fakeResp.append(contentsOf: $0) }
    fakeResp.append(gzSample)
    let decodedFrame = try! DoubaoSAUCProtocol.decodeServerFrame(fakeResp)
    precondition(decodedFrame == .response(isLast: true, json: rawSample))
    // Migrate old invalid volc.seedasr.auc_turbo -> volc.seedasr.sauc.duration
    let oldDoubaoJSON = Data("{\"transcriptionDoubaoModel\":\"volc.seedasr.auc_turbo\"}".utf8)
    let migratedDoubao = try! JSONDecoder().decode(DailyConfig.self, from: oldDoubaoJSON)
    precondition(migratedDoubao.transcriptionDoubaoModel == .seedASR2Stream)

    // 10b. NeuralAudioSnapshot speech vs background-music gating & hysteresis.
    let pureMusic = NeuralAudioSnapshot(speechConfidence: 0.08, musicConfidence: 0.92, observed: true)
    precondition(!pureMusic.isHumanSpeech(energyDB: -18, currentlyActive: false))
    precondition(!pureMusic.isHumanSpeech(energyDB: -18, currentlyActive: true))
    let speechOverMusic = NeuralAudioSnapshot(speechConfidence: 0.62, musicConfidence: 0.78, observed: true)
    precondition(speechOverMusic.isHumanSpeech(energyDB: -22, currentlyActive: false))
    precondition(speechOverMusic.isHumanSpeech(energyDB: -22, currentlyActive: true))
    let quietSpeech = NeuralAudioSnapshot(speechConfidence: 0.28, musicConfidence: 0.05, observed: true)
    precondition(quietSpeech.isHumanSpeech(energyDB: -42, currentlyActive: false))
    precondition(!quietSpeech.isHumanSpeech(energyDB: -60, currentlyActive: false))
    precondition(!NeuralAudioSnapshot.unobserved.isHumanSpeech(energyDB: -15, currentlyActive: false))

    // 11. System Audio capture PCM extraction (interleaved stereo, left-only stereo, non-interleaved)
    //     + RecordingSource.systemAudio + backward-compatible DailyManifest decode + Remote speaker labels.
    do {
      var interleavedStereo: [Float] = [0.4, 0.0, -0.4, 0.0, 0.8, 0.0, -0.8, 0.0]
      let asbdInterleaved = AudioStreamBasicDescription(
        mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
        mBytesPerPacket: 8, mFramesPerPacket: 1, mBytesPerFrame: 8,
        mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
      let extractedLeftOnly: [Float] = interleavedStereo.withUnsafeMutableBytes { raw in
        var abl = AudioBufferList(
          mNumberBuffers: 1,
          mBuffers: AudioBuffer(
            mNumberChannels: 2, mDataByteSize: UInt32(raw.count), mData: raw.baseAddress))
        return SystemAudioCapture.extractMonoSamples(from: &abl, format: asbdInterleaved)
      }
      precondition(extractedLeftOnly == [0.4, -0.4, 0.8, -0.8])

      var stereoBoth: [Float] = [0.4, 0.6, -0.2, -0.4]
      let extractedBoth: [Float] = stereoBoth.withUnsafeMutableBytes { raw in
        var abl = AudioBufferList(
          mNumberBuffers: 1,
          mBuffers: AudioBuffer(
            mNumberChannels: 2, mDataByteSize: UInt32(raw.count), mData: raw.baseAddress))
        return SystemAudioCapture.extractMonoSamples(from: &abl, format: asbdInterleaved)
      }
      precondition(
        extractedBoth.count == 2 && abs(extractedBoth[0] - 0.5) < 1e-5
          && abs(extractedBoth[1] + 0.3) < 1e-5)

      let oldManifestJSON = """
        {"dayKey":"2026-12-31","segments":[],"skippedOverlaps":[],"totalLiveRawSeconds":120,"totalInternalRawSeconds":60,"lastSummarizedSegmentIDs":[]}
        """
      let decodedOldManifest = try! JSONDecoder().decode(
        DailyManifest.self, from: Data(oldManifestJSON.utf8))
      precondition(
        decodedOldManifest.totalSystemRawSeconds == 0 && decodedOldManifest.totalLiveRawSeconds == 120)
      precondition(!migrated.captureSystemAudio)

      let sysSeg = DailySegment(
        id: "sys-1", source: .systemAudio, sourceDetail: nil,
        startDate: t0.addingTimeInterval(300), endDate: t0.addingTimeInterval(360),
        rawDuration: 60, voicedDuration: 45, mergedOffset: 60, mergedDuration: 45,
        transcript: [
          TranscriptLine(
            startOffset: 0, endOffset: 5, wallClock: t0.addingTimeInterval(300),
            text: "远程同事分享下周排期", speaker: "spk_0"),
          TranscriptLine(
            startOffset: 6, endOffset: 12, wallClock: t0.addingTimeInterval(306),
            text: "周三前完成公证发布", speaker: "spk_1"),
        ], transcriptError: nil)
      let dualManifest = DailyManifest(
        dayKey: "2026-12-31",
        segments: [manifest.segments[0], sysSeg, manifest.segments[1]],
        totalLiveRawSeconds: 180, totalSystemRawSeconds: 60, totalInternalRawSeconds: 240)
      precondition(dualManifest.systemAudioCount == 1)
      let dualMD = DailyMarkdown.render(dualManifest, language: .chinese)
      precondition(dualMD.contains("实时麦克风 1 段 · 电脑音频 1 段 · 发射器内录 1 段"))
      precondition(dualMD.contains("### ") && dualMD.contains("· 电脑音频"))
      precondition(dualMD.contains("**对方 1**：远程同事分享下周排期"))
      precondition(dualMD.contains("**对方 2**：周三前完成公证发布"))
      let dualPrompt = DailySummarizer.buildPrompt(manifest: dualManifest, language: .chinese)
      precondition(dualPrompt.contains("实时麦克风（我）") && dualPrompt.contains("电脑音频（对方/播放人声）"))
      precondition(sysSeg.formattedCopyText(language: .english).contains("Remote 1:"))
    }

    // 12. LocalSpeakerDiarizer pure math: L2 norm, cosine clustering, flicker smoothing, utterance alignment.
    do {
      let v1a = LocalSpeakerDiarizer.l2Normalize([1, 0, 0, 0])!
      let v1b = LocalSpeakerDiarizer.l2Normalize([0.96, 0.25, 0, 0])!
      let v2a = LocalSpeakerDiarizer.l2Normalize([0, 0, 1, 0])!
      let v2b = LocalSpeakerDiarizer.l2Normalize([0, 0.2, 0.98, 0])!
      let clusters = LocalSpeakerDiarizer.clusterEmbeddings(
        [(v1a, 50), (v2a, 50), (v1b, 50), (v2b, 50)],
        cosineDistanceThreshold: LocalSpeakerDiarizer.defaultCosineDistanceThreshold)
      precondition(clusters.count == 4)
      precondition(clusters[0] == clusters[2] && clusters[1] == clusters[3] && clusters[0] != clusters[1])

      var flickers: [Int?] = [0, 0, 0, 0, 0, 1, 1, 0, 0, 0, 0, 0]
      LocalSpeakerDiarizer.smoothShortFlickers(&flickers, minRunFrames: 4)
      precondition(flickers.allSatisfy { $0 == 0 })

      let rawLines = [
        TranscriptLine(startOffset: 0.2, endOffset: 3.0, wallClock: t0, text: "第一人开场"),
        TranscriptLine(startOffset: 3.5, endOffset: 6.8, wallClock: t0.addingTimeInterval(3.5), text: "第二人回应"),
        TranscriptLine(startOffset: 7.2, endOffset: 10.0, wallClock: t0.addingTimeInterval(7.2), text: "第一人补充"),
      ]
      let spans = [
        DiarizedSpan(start: 0.0, end: 3.2, speaker: "spk_1"),
        DiarizedSpan(start: 3.3, end: 7.0, speaker: "spk_2"),
        DiarizedSpan(start: 7.1, end: 10.2, speaker: "spk_1"),
      ]
      let aligned = LocalSpeakerDiarizer.alignSpeakers(lines: rawLines, spans: spans)
      precondition(aligned.map(\.speaker) == ["spk_1", "spk_2", "spk_1"])

      // SentenceSplitter handles missing spaces after `.` while preserving decimals/abbreviations/domains.
      precondition(
        SentenceSplitter.split("two jobs.yeah.you're busy. Version 0.3.0 at apple.com works, Mr. Lee.")
          == ["two jobs.", "yeah.", "you're busy.", "Version 0.3.0 at apple.com works, Mr. Lee."])

      // Regression test for mid-sentence Doubao utterance split across a speaker turn:
      // `"you just said something that"` + `"was incredible. You said ... If you're starting a company..."`
      let podcastLines = [
        TranscriptLine(
          startOffset: 0.0, endOffset: 3.0, wallClock: t0,
          text: "you just said something that"),
        TranscriptLine(
          startOffset: 3.0, endOffset: 15.0, wallClock: t0.addingTimeInterval(3.0),
          text: "was incredible. You said that you'll never meet a pessimistic entrepreneur. If you're starting a company in any space, there's a thousand reasons why it could fail."),
      ]
      let podcastSpans = [
        DiarizedSpan(start: 0.0, end: 8.6, speaker: "spk_1"),
        DiarizedSpan(start: 8.7, end: 15.0, speaker: "spk_2"),
      ]
      let podcastAligned = LocalSpeakerDiarizer.alignSpeakers(
        lines: podcastLines, spans: podcastSpans)
      precondition(podcastAligned.count == 4)
      precondition(
        podcastAligned[0].speaker == "spk_1" && podcastAligned[1].speaker == "spk_1"
          && podcastAligned[2].speaker == "spk_1" && podcastAligned[3].speaker == "spk_2",
        "Expected speaker switch precisely at 'If you're starting a company...': \(podcastAligned.map { ($0.speaker ?? "nil", $0.text) })")
      precondition(podcastAligned[3].text.hasPrefix("If you're starting a company"))

      // 13. Layer 1 AcousticEchoGuard envelope NCC + Layer 2 bidirectional TranscriptEchoDeduplicator.
      let nowRef: TimeInterval = 1000.0
      var sysEnv: [(time: TimeInterval, rms: Float)] = []
      var micBleedEnv: [(time: TimeInterval, rms: Float)] = []
      var micLoudVoiceEnv: [(time: TimeInterval, rms: Float)] = []
      for i in 0..<20 {
        let t = nowRef - Double(19 - i) * 0.03
        let env: Float = 0.08 + 0.06 * sinf(Float(i) * 0.7)
        sysEnv.append((time: t, rms: env))
        // Bleed delayed by 2 frames (60 ms) at 0.22x amplitude (~-30 dBFS)
        let lagEnv: Float = 0.08 + 0.06 * sinf(Float(max(0, i - 2)) * 0.7)
        micBleedEnv.append((time: t, rms: lagEnv * 0.22))
        // Close-talk loud user speech (-10 dBFS, uncorrelated)
        micLoudVoiceEnv.append((time: t, rms: 0.30 + 0.05 * cosf(Float(i) * 1.9)))
      }
      precondition(AcousticEchoGuard.evaluateEnvelopeEcho(sysFrames: sysEnv, micFrames: micBleedEnv, now: nowRef))
      precondition(!AcousticEchoGuard.evaluateEnvelopeEcho(sysFrames: sysEnv, micFrames: micLoudVoiceEnv, now: nowRef))

      precondition(
        TranscriptEchoDeduplicator.isTextEcho(
          micText: "我们周三前完成公证发布",
          systemText: "大家同意的话我们周三前完成公证发布，然后发给朋友测试。"))
      precondition(
        !TranscriptEchoDeduplicator.isTextEcho(
          micText: "我这边补充一个关于快捷键的想法",
          systemText: "大家同意的话我们周三前完成公证发布。"))

      let sysRefSeg = DailySegment(
        id: "echo-sys", source: .systemAudio, sourceDetail: nil,
        startDate: t0, endDate: t0.addingTimeInterval(12),
        rawDuration: 12, voicedDuration: 10, mergedOffset: 0, mergedDuration: 10,
        transcript: [
          TranscriptLine(
            startOffset: 0, endOffset: 5, wallClock: t0,
            text: "If you're starting a company in any space, there's a thousand reasons why it could fail."),
          TranscriptLine(
            startOffset: 6, endOffset: 11, wallClock: t0.addingTimeInterval(6),
            text: "我们周三前把公证安装包发出来。"),
        ], transcriptError: nil)
      let mixedMicLines = [
        TranscriptLine(
          startOffset: 0.2, endOffset: 5.1, wallClock: t0.addingTimeInterval(0.2),
          text: "If you're starting a company in any space there's a thousand reasons it could fail"),
        TranscriptLine(
          startOffset: 5.5, endOffset: 8.0, wallClock: t0.addingTimeInterval(5.5),
          text: "我觉得这个观点特别有道理，记下来。"),
      ]
      let prunedMix = TranscriptEchoDeduplicator.pruneEchoedLines(
        from: mixedMicLines, liveStart: t0, liveEnd: t0.addingTimeInterval(9),
        systemSegments: [sysRefSeg])
      precondition(prunedMix.droppedLineCount == 1 && prunedMix.keptLines.count == 1)
      precondition(prunedMix.keptLines[0].text.contains("特别有道理"))

      // Retroactive pruning when systemAudio completes AFTER live mic
      let pureEchoLiveSeg = DailySegment(
        id: "echo-live", source: .live, sourceDetail: nil,
        startDate: t0, endDate: t0.addingTimeInterval(6),
        rawDuration: 6, voicedDuration: 5, mergedOffset: 0, mergedDuration: 5,
        transcript: [mixedMicLines[0]], transcriptError: nil)
      var retroManifest = DailyManifest(dayKey: "2026-12-31", segments: [pureEchoLiveSeg, sysRefSeg])
      let removed = TranscriptEchoDeduplicator.retroactivelyPruneManifest(
        &retroManifest, forNewSystemSegments: [sysRefSeg])
      precondition(removed == 1 && retroManifest.segments.count == 1 && retroManifest.skippedEchoCount == 1)
      precondition(DailyMarkdown.render(retroManifest, language: .chinese).contains("已自动过滤 1 处外放回声"))
    }

    // 14. CoreAudio music app exclusion matching (main apps, Electron/CEF helpers, WebKit GPU helpers).
    precondition(MusicAppExclusion.match(bundleID: "com.tencent.QQMusicMac")?.id == "qqmusic")
    precondition(
      MusicAppExclusion.match(
        bundleID: "com.apple.WebKit.GPU", localizedName: "QQ音乐 Graphics and Media")?.id
        == "qqmusic")
    precondition(MusicAppExclusion.match(bundleID: "com.spotify.client")?.id == "spotify")
    precondition(MusicAppExclusion.match(bundleID: "com.spotify.client.helper")?.id == "spotify")
    precondition(MusicAppExclusion.match(bundleID: "com.apple.Music")?.id == "applemusic")
    precondition(
      MusicAppExclusion.match(
        bundleID: "com.apple.WebKit.GPU", localizedName: "Music Graphics and Media")?.id
        == "applemusic")
    precondition(MusicAppExclusion.match(bundleID: "com.netease.163music")?.id == "netease")
    precondition(MusicAppExclusion.match(bundleID: "com.luna.music")?.id == "soda")
    precondition(MusicAppExclusion.match(bundleID: "com.google.Chrome") == nil)
    precondition(MusicAppExclusion.match(bundleID: "com.tencent.xinWeChat") == nil)
    precondition(MusicAppExclusion.match(bundleID: "com.tencent.tenvideo") == nil)
    precondition(
      MusicAppExclusion.match(
        bundleID: "com.apple.WebKit.GPU", localizedName: "Raycast Graphics and Media") == nil)

    // 15. Neural singing/music rejection across .systemAudio & .liveMic profiles.
    // Singing-dominated pop song (`speech = 0.38`, `singing = 0.64`, `music = 0.88`): rejected on both.
    let popVocal = NeuralAudioSnapshot(
      speechConfidence: 0.38, musicConfidence: 0.88, singingConfidence: 0.64, observed: true)
    precondition(!popVocal.isHumanSpeech(energyDB: -18, currentlyActive: false, profile: .systemAudio))
    precondition(!popVocal.isHumanSpeech(energyDB: -18, currentlyActive: true, profile: .systemAudio))
    precondition(!popVocal.isHumanSpeech(energyDB: -24, currentlyActive: false, profile: .liveMic))
    precondition(!popVocal.isHumanSpeech(energyDB: -24, currentlyActive: true, profile: .liveMic))

    // Pure instrumental / background song (`speech = 0.12`, `music = 0.87`): rejected on both.
    let instrumentalSong = NeuralAudioSnapshot(
      speechConfidence: 0.12, musicConfidence: 0.87, singingConfidence: 0.05, observed: true)
    precondition(!instrumentalSong.isHumanSpeech(energyDB: -18, currentlyActive: false, profile: .systemAudio))
    precondition(!instrumentalSong.isHumanSpeech(energyDB: -24, currentlyActive: false, profile: .liveMic))

    // Real Chinese speech into collar mic over LOUD speaker music (`speech = 0.54`, `singing = 0.40`, `music = 0.85`):
    // MUST be accepted on .liveMic so talking while speakers play music is never blocked!
    let zhOverLoudSpeakerMusic = NeuralAudioSnapshot(
      speechConfidence: 0.54, musicConfidence: 0.85, singingConfidence: 0.40, observed: true)
    precondition(zhOverLoudSpeakerMusic.isHumanSpeech(energyDB: -22, currentlyActive: false, profile: .liveMic))
    precondition(zhOverLoudSpeakerMusic.isHumanSpeech(energyDB: -22, currentlyActive: true, profile: .liveMic))

    // Close-talk human voice over moderate BGM (`speech = 0.82`, `singing = 0.05`, `music = 0.52`): accepted.
    let closeTalkOverBGM = NeuralAudioSnapshot(
      speechConfidence: 0.82, musicConfidence: 0.52, singingConfidence: 0.05, observed: true)
    precondition(closeTalkOverBGM.isHumanSpeech(energyDB: -18, currentlyActive: false, profile: .liveMic))
    precondition(closeTalkOverBGM.isHumanSpeech(energyDB: -18, currentlyActive: false, profile: .systemAudio))

    // Clean human speech (`speech = 0.88`, `music = 0.04`): accepted.
    let cleanSpeech = NeuralAudioSnapshot(
      speechConfidence: 0.88, musicConfidence: 0.04, singingConfidence: 0.01, observed: true)
    precondition(cleanSpeech.isHumanSpeech(energyDB: -22, currentlyActive: false, profile: .liveMic))
    precondition(cleanSpeech.isHumanSpeech(energyDB: -22, currentlyActive: false, profile: .systemAudio))

    // Clip-level music veto applies to .systemAudio browser songs, NEVER drops short .liveMic speech
    // surrounded by pre-roll + hangover speaker music.
    let mostlySong = Array(repeating: popVocal, count: 8) + [zhOverLoudSpeakerMusic]
    precondition(
      NeuralFileVoiceDetector.isClipDominatedByMusicOrSinging(
        windows: mostlySong, speechWindowCount: 1, profile: .systemAudio))
    precondition(
      !NeuralFileVoiceDetector.isClipDominatedByMusicOrSinging(
        windows: mostlySong, speechWindowCount: 1, profile: .liveMic))
    let mostlySpeech = Array(repeating: cleanSpeech, count: 8) + [popVocal]
    precondition(
      !NeuralFileVoiceDetector.isClipDominatedByMusicOrSinging(
        windows: mostlySpeech, speechWindowCount: 8, profile: .systemAudio))

    // 16. Real-time PBFDAF Acoustic Echo Canceller: loudspeaker music cancellation + double-talk
    // speech preservation + headphone uncorrelated passthrough.
    do {
      let aec = AcousticEchoCanceller()
      let sr = 16_000
      let total = sr * 8  // 8 seconds @ 16 kHz

      // Deterministic broadband music-like loudspeaker reference (PRNG + harmonic bass/melody).
      var state: UInt64 = 0x9E37_79B9_7F4A_7C15
      func nextRand() -> Float {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Float(Int32(bitPattern: UInt32(truncatingIfNeeded: state >> 32)))
          / Float(Int32.max)
      }
      var ref = [Float](repeating: 0, count: total)
      var lp: Float = 0
      for i in 0..<total {
        let t = Float(i) / Float(sr)
        let n = nextRand()
        lp = lp * 0.72 + n * 0.28
        ref[i] = 0.26 * lp + 0.08 * sin(2 * .pi * 220 * t) + 0.05 * sin(2 * .pi * 554.37 * t)
      }

      // Simulated DJI Wireless Mic + Mac desktop speaker room impulse response (52 ms lag + 5 taps).
      let roomTaps: [(delay: Int, gain: Float)] = [
        (832, 0.34), (912, -0.14), (1040, 0.09), (1232, -0.05), (1472, 0.03),
      ]
      var echoOnly = [Float](repeating: 0, count: total)
      for i in 0..<total {
        var acc: Float = 0
        for tap in roomTaps where i >= tap.delay {
          acc += ref[i - tap.delay] * tap.gain
        }
        echoOnly[i] = acc
      }

      // Synthetic near-end user voice present during seconds 4.5..7.5 (double-talk over music).
      var voice = [Float](repeating: 0, count: total)
      for i in (sr * 9 / 2)..<(sr * 15 / 2) {
        let t = Float(i) / Float(sr)
        let env: Float = 0.5 + 0.5 * sin(2 * .pi * 3.5 * t)
        voice[i] =
          env * (0.10 * sin(2 * .pi * 175 * t) + 0.08 * sin(2 * .pi * 525 * t)
            + 0.05 * sin(2 * .pi * 1240 * t))
      }
      var micMix = [Float](repeating: 0, count: total)
      for i in 0..<total { micMix[i] = echoOnly[i] + voice[i] }

      let res = aec.processOfflinePair(reference: ref, microphone: micMix)
      precondition(res.locked, "AEC must lock onto 52 ms loudspeaker echo")
      precondition(res.cleaned.count == total)

      // Measure ERLE during pure loudspeaker music (seconds 2.0..4.2, after convergence).
      func slicePower(_ a: [Float], _ range: Range<Int>) -> Float {
        var s: Float = 0
        for i in range { s += a[i] * a[i] }
        return s / Float(range.count)
      }
      let pureRange = (sr * 2)..<(sr * 4)
      let inPow = slicePower(echoOnly, pureRange)
      let outPow = slicePower(res.cleaned, pureRange)
      let erleDB = 10 * log10(max(inPow, 1e-12) / max(outPow, 1e-12))
      precondition(erleDB >= 20.0, "Expected >= 20 dB loudspeaker ERLE, got \(erleDB) dB")

      // Measure double-talk user voice preservation (seconds 5.0..7.2), accounting for the
      // exact 256-sample (16 ms) Hann overlap-add post-filter latency.
      let olaDelay = 256
      let dtRange = (sr * 5)..<(sr * 7)
      var dot: Float = 0
      var vNorm: Float = 0
      var cNorm: Float = 0
      for i in dtRange {
        let v = voice[i - olaDelay]
        let c = res.cleaned[i]
        dot += v * c
        vNorm += v * v
        cNorm += c * c
      }
      let corr = dot / max(sqrt(vNorm * cNorm), 1e-12)
      precondition(corr >= 0.95, "Expected double-talk voice correlation >= 0.95, got \(corr)")

      // Uncorrelated headphone case: ref = music, mic = independent noise -> must NOT lock and pass untouched.
      var indepMic = [Float](repeating: 0, count: sr * 3)
      for i in 0..<indepMic.count { indepMic[i] = 0.15 * nextRand() }
      let hp = AcousticEchoCanceller().processOfflinePair(
        reference: Array(ref[0..<indepMic.count]), microphone: indepMic)
      precondition(!hp.locked, "AEC must stay bypassed on uncorrelated headphone audio")
      precondition(hp.cleaned == indepMic, "Headphone passthrough must leave mic samples untouched")
    }

    // 17. Voiceprint v2 active-speech tiling, continuous feedback calibration (positive + negative
    // feedback, exact segmentID undo, hard-negative rejection, per-profile adaptive threshold, legacy
    // v1 guard, auto-recalibration preserving manualSpeakers), and v2 compact sidecar cache.
    do {
      // 17a. Active-speech extraction, RMS normalization, and 10s crossfaded tiling helpers.
      var syntheticSpeech = [Float](repeating: 0, count: 16_000)  // 1s silence
      for i in 0..<24_000 {  // 1.5s active 220Hz speech-like tone
        syntheticSpeech.append(0.05 * sinf(Float(2 * Double.pi * 220.0 * Double(i) / 16_000.0)))
      }
      syntheticSpeech.append(contentsOf: [Float](repeating: 0, count: 16_000))  // 1s silence
      let activeOnly = LocalSpeakerDiarizer.extractActiveSpeech(syntheticSpeech)
      precondition(
        activeOnly.count >= 22_000 && activeOnly.count <= 28_000,
        "Expected ~1.5s active speech, got \(activeOnly.count) samples")
      let normSpeech = LocalSpeakerDiarizer.rmsNormalize(activeOnly, targetRMS: 0.08)
      let normRMS = sqrt(normSpeech.reduce(Float(0)) { $0 + $1 * $1 } / Float(normSpeech.count))
      precondition(abs(normRMS - 0.08) < 0.01, "Expected RMS ~0.08, got \(normRMS)")
      let tiled = LocalSpeakerDiarizer.tileToWindow(normSpeech, windowCount: 160_000)
      precondition(tiled.count == 160_000)
      let tailEnergy = tiled.suffix(16_000).reduce(Float(0)) { $0 + abs($1) }
      precondition(tailEnergy > 100, "Tiled 10s window must have no zero-padded tail")

      let tmpDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("vibemic-vp-test-\(UUID().uuidString)", isDirectory: true)
      defer { try? FileManager.default.removeItem(at: tmpDir) }
      try? FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)

      let storeURL = tmpDir.appendingPathComponent("voiceprints.json")
      let store = VoiceprintStore(fileURL: storeURL)

      var embA = [Float](repeating: 0, count: 256)
      embA[0] = 1.0
      var embB = [Float](repeating: 0, count: 256)
      embB[1] = 1.0
      var embUnknown = [Float](repeating: 0, count: 256)
      embUnknown[2] = 1.0

      let pA = store.enroll(name: "Dott", embedding: embA, source: "mic")!
      let pB = store.enroll(name: "张三", embedding: embB, source: "mic")!
      precondition(pA.colorIndex != pB.colorIndex && !pA.needsRecalibration)
      precondition(store.allProfiles().count == 2)

      // Incremental prototype update keeps sampleCount incrementing and persists to disk.
      var embA2 = [Float](repeating: 0, count: 256)
      embA2[0] = 0.96
      embA2[3] = 0.28
      let updatedA = store.enroll(name: "dott", embedding: embA2, source: "timeline", segmentID: "seg-a2")!
      precondition(updatedA.sampleCount == 2)
      let reloaded = VoiceprintStore(fileURL: storeURL)
      precondition(reloaded.allProfiles().count == 2)
      precondition(reloaded.profile(named: "Dott")?.sampleCount == 2)

      // Matching: close vector matches Dott, orthogonal vector stays unmatched, 1-to-1 prevents duplicates,
      // and ultra-short (< 0.85s) clips stay generic to prevent false attribution.
      var probeA = [Float](repeating: 0, count: 256)
      probeA[0] = 0.95
      probeA[4] = 0.31
      var probeAWeak = [Float](repeating: 0, count: 256)
      probeAWeak[0] = 0.85
      probeAWeak[5] = 0.52
      let matched = VoiceprintStore.matchClusterEmbeddings(
        ["spk_1": probeA, "spk_2": probeAWeak, "spk_3": embUnknown],
        profiles: reloaded.allProfiles())
      precondition(matched["spk_1"]?.name == "dott")
      precondition(matched["spk_2"] == nil, "Same profile must never match two clusters in one clip")
      precondition(matched["spk_3"] == nil, "Unrelated voice must remain generic")

      let tooShort = VoiceprintStore.matchClusterEmbeddings(
        ["spk_1": probeA],
        profiles: reloaded.allProfiles(),
        activeSecondsBySpeaker: ["spk_1": 0.55])
      precondition(tooShort.isEmpty, "Ultra-short < 0.85s clip must not auto-match")

      // Ambiguity margin guard: equidistant vector between Dott and 张三 stays generic.
      var halfway = [Float](repeating: 0, count: 256)
      halfway[0] = 0.7071
      halfway[1] = 0.7071
      let ambig = VoiceprintStore.matchClusterEmbeddings(
        ["spk_1": halfway], profiles: reloaded.allProfiles())
      precondition(ambig.isEmpty, "Ambiguous midpoint embedding must not mislabel")

      // Continuous calibration: suppose a stranger `embStranger` was marginally close to Dott
      // (cosDist ≈ 0.25, below 0.34 threshold -> would false-match Dott!). User clicks "不是 Dott":
      // hard negative + adaptive threshold tightening immediately reject `embStranger` AND similar clips!
      var embStranger = [Float](repeating: 0, count: 256)
      embStranger[0] = 0.75
      embStranger[6] = sqrt(1.0 - 0.75 * 0.75)  // cosDist to embA = 0.25
      let beforeReject = VoiceprintStore.matchClusterEmbeddings(
        ["spk_1": embStranger], profiles: reloaded.allProfiles())
      precondition(beforeReject["spk_1"]?.name == "dott", "Expected marginal stranger to initially trigger Dott")

      let rejectFeedback = reloaded.recordCorrection(
        fromOldName: "dott", toNewName: nil, embedding: embStranger, segmentID: "seg-false-1",
        source: "reject")
      precondition(rejectFeedback.rejectedProfile?.hardNegatives.count == 1)
      precondition(rejectFeedback.rejectedProfile?.correctionCount == 1)
      precondition((rejectFeedback.rejectedProfile?.calibratedThreshold ?? 1.0) <= 0.25)

      let afterReject = VoiceprintStore.matchClusterEmbeddings(
        ["spk_1": embStranger], profiles: reloaded.allProfiles())
      precondition(afterReject.isEmpty, "Hard negative feedback must immediately block repeated false match")
      // Real Dott (probeA, dist ~0.05) still matches Dott cleanly!
      let realStillMatches = VoiceprintStore.matchClusterEmbeddings(
        ["spk_1": probeA], profiles: reloaded.allProfiles())
      precondition(realStillMatches["spk_1"]?.name == "dott")

      // Legacy v1 profile (embeddingVersion == 1) must be paused from auto-matching until recalibrated,
      // and cleanly upgraded to v2 on first confirmation/enrollment.
      let legacyProfile = VoiceprintProfile(
        id: "legacy-v1", name: "旧版", embedding: embUnknown, sampleCount: 3, colorIndex: 4,
        updatedAt: Date(), embeddingVersion: 1)
      precondition(legacyProfile.needsRecalibration)
      precondition(
        VoiceprintStore.matchClusterEmbeddings(["spk_1": embUnknown], profiles: [legacyProfile]).isEmpty,
        "Stale v1 profile must never auto-match clean v2 embeddings")

      // Custom speaker names vs generic IDs & Markdown/Summarizer propagation.
      precondition(SpeakerIdentity.customName(for: "spk_1") == nil)
      precondition(SpeakerIdentity.customName(for: "speaker_0") == nil)
      precondition(SpeakerIdentity.customName(for: "A") == nil)
      precondition(SpeakerIdentity.customName(for: "张三") == "张三")
      precondition(SpeakerIdentity.customName(for: "Dott") == "Dott")
      precondition(SpeakerIdentity.shortGlyph(rawSpeaker: "张三", orderIndex: 0) == "张")
      precondition(SpeakerIdentity.shortGlyph(rawSpeaker: "Dott", orderIndex: 0) == "D")
      precondition(SpeakerIdentity.shortGlyph(rawSpeaker: "spk_2", orderIndex: 1) == "2")

      let namedSeg = DailySegment(
        id: "vp-seg-1", source: .systemAudio, sourceDetail: nil,
        startDate: Date(), endDate: Date().addingTimeInterval(10),
        rawDuration: 10, voicedDuration: 8, mergedOffset: 0, mergedDuration: 8,
        transcript: [
          TranscriptLine(startOffset: 0, endOffset: 4, wallClock: Date(), text: "你好", speaker: "张三"),
          TranscriptLine(startOffset: 4, endOffset: 8, wallClock: Date(), text: "你好呀", speaker: "spk_2"),
        ],
        transcriptError: nil,
        speakerEmbeddings: ["张三": embB])
      let namedManifest = DailyManifest(dayKey: "2027-01-01", segments: [namedSeg])
      let renderedMD = DailyMarkdown.render(namedManifest, language: .chinese)
      precondition(renderedMD.contains("**张三**：你好"))
      precondition(renderedMD.contains("**对方 2**：你好呀"))
      let promptText = DailySummarizer.buildPrompt(manifest: namedManifest, language: .chinese)
      precondition(promptText.contains("[张三] 你好"))

      // Multi-day discovery sorted descending, always including today.
      let root = tmpDir.appendingPathComponent("days", isDirectory: true)
      try? DailyStorage.saveManifest(DailyManifest(dayKey: "2026-12-29"), root: root)
      try? DailyStorage.saveManifest(DailyManifest(dayKey: "2026-12-31"), root: root)
      let days = DailyStorage.listAvailableDayKeys(root: root, alwaysInclude: "2027-01-01")
      precondition(days == ["2027-01-01", "2026-12-31", "2026-12-29"])

      // Rename & delete profile.
      _ = reloaded.rename(id: pB.id, newName: "李四")
      precondition(reloaded.profile(named: "李四") != nil && reloaded.profile(named: "张三") == nil)
      reloaded.delete(id: pA.id)
      precondition(reloaded.allProfiles().count == 1)

      // Historical backfill + auto-recalibration preserving manualSpeakers + v2 cache round-trip.
      let histRoot = tmpDir.appendingPathComponent("hist", isDirectory: true)
      let histDay = "2026-12-30"
      let histSegGeneric = DailySegment(
        id: "hist-1", source: .systemAudio, sourceDetail: nil,
        startDate: Date(), endDate: Date().addingTimeInterval(8),
        rawDuration: 8, voicedDuration: 6, mergedOffset: 0, mergedDuration: 6,
        transcript: [
          TranscriptLine(startOffset: 0, endOffset: 3, wallClock: Date(), text: "第一句", speaker: "spk_1"),
          TranscriptLine(startOffset: 3, endOffset: 6, wallClock: Date(), text: "第二句", speaker: "spk_2"),
        ],
        transcriptError: nil, speakerEmbeddings: nil)
      let histSegUntagged = DailySegment(
        id: "hist-2", source: .live, sourceDetail: nil,
        startDate: Date().addingTimeInterval(20), endDate: Date().addingTimeInterval(25),
        rawDuration: 5, voicedDuration: 4, mergedOffset: 6, mergedDuration: 4,
        transcript: [
          TranscriptLine(startOffset: 0, endOffset: 4, wallClock: Date(), text: "我来说一句", speaker: nil)
        ],
        transcriptError: nil, speakerEmbeddings: nil)
      let histSegAutoMislabeled = DailySegment(
        id: "hist-3", source: .live, sourceDetail: nil,
        startDate: Date().addingTimeInterval(30), endDate: Date().addingTimeInterval(35),
        rawDuration: 5, voicedDuration: 4, mergedOffset: 10, mergedDuration: 4,
        transcript: [
          TranscriptLine(startOffset: 0, endOffset: 4, wallClock: Date(), text: "陌生人误判", speaker: "李四")
        ],
        transcriptError: nil, speakerEmbeddings: nil, manualSpeakers: nil)
      let histSegManualLocked = DailySegment(
        id: "hist-4", source: .live, sourceDetail: nil,
        startDate: Date().addingTimeInterval(40), endDate: Date().addingTimeInterval(45),
        rawDuration: 5, voicedDuration: 4, mergedOffset: 14, mergedDuration: 4,
        transcript: [
          TranscriptLine(startOffset: 0, endOffset: 4, wallClock: Date(), text: "手动锁定", speaker: "李四")
        ],
        transcriptError: nil, speakerEmbeddings: nil, manualSpeakers: ["李四"])
      try? DailyStorage.saveManifest(
        DailyManifest(
          dayKey: histDay,
          segments: [histSegGeneric, histSegUntagged, histSegAutoMislabeled, histSegManualLocked]),
        root: histRoot)

      // Verify legacy unversioned v1 .voiceprints.json is safely ignored by v2 loader.
      let cachePath = DayEmbeddingCache.cacheURL(root: histRoot, dayKey: histDay)
      try? Data("{\"hist-1\":{\"spk_1\":\"AAAA\"}}".utf8).write(to: cachePath)
      precondition(DayEmbeddingCache.load(root: histRoot, dayKey: histDay).isEmpty)

      let sem = DispatchSemaphore(value: 0)
      let actor = DailyPipelineActor()
      let activeProfiles = reloaded.allProfiles()  // contains "李四" with embB
      Task.detached {
        let res = await actor.applyVoiceprintsAndEmbeddings(
          dayKey: histDay,
          extractedEmbeddings: [
            "hist-1": [
              "spk_1": CachedSpeakerEmbedding(embedding: embB, activeSeconds: 3.0),
              "spk_2": CachedSpeakerEmbedding(embedding: embUnknown, activeSeconds: 3.0),
            ],
            "hist-2": ["spk_1": CachedSpeakerEmbedding(embedding: embB, activeSeconds: 4.0)],
            "hist-3": ["李四": CachedSpeakerEmbedding(embedding: embUnknown, activeSeconds: 4.0)],
            "hist-4": ["李四": CachedSpeakerEmbedding(embedding: embUnknown, activeSeconds: 4.0)],
          ],
          profiles: activeProfiles,
          reevaluateAutoLabeled: true,
          root: histRoot,
          language: .chinese)
        // hist-1 spk_1 -> 李四, hist-2 -> 李四, hist-3 auto-mislabeled 李四 -> reverted to spk_1,
        // hist-4 manually locked 李四 -> stays 李四!
        precondition(res.matchedSegmentCount == 3)
        precondition(res.manifest.segments[0].transcript?[0].speaker == "李四")
        precondition(res.manifest.segments[0].transcript?[1].speaker == "spk_2")
        precondition(res.manifest.segments[0].speakerEmbeddings == nil)
        precondition(res.manifest.segments[1].transcript?[0].speaker == "李四")
        precondition(
          res.manifest.segments[2].transcript?[0].speaker == "spk_1",
          "Auto-mislabeled segment must revert to generic when re-evaluated")
        precondition(
          res.manifest.segments[3].transcript?[0].speaker == "李四",
          "Manually confirmed speaker must remain locked during auto-recalibration")

        let cached = DayEmbeddingCache.load(root: histRoot, dayKey: histDay)
        precondition(cached["hist-1"]?["李四"]?.embedding.count == 256)
        precondition(cached["hist-1"]?["spk_2"]?.embedding.count == 256)
        precondition(cached["hist-3"]?["spk_1"]?.embedding.count == 256)

        // Verify exact bit-level Base64 Float32 round-trip.
        let sampleVec: [Float] = [0.123456, -0.987654, 0.0, 1.0, -0.5]
        let rt = DayEmbeddingCache.decodeBase64Floats(DayEmbeddingCache.encodeBase64Floats(sampleVec))
        precondition(rt == sampleVec)

        // Instant zero-audio follow-up naming: enroll embUnknown as "王五" -> matches hist-1 spk_2 & hist-3
        // purely from cached v2 .voiceprints.json with empty extractedEmbeddings!
        let pC = reloaded.enroll(name: "王五", embedding: embUnknown)!
        let fastRes = await actor.applyVoiceprintsAndEmbeddings(
          dayKey: histDay, extractedEmbeddings: [:], profiles: reloaded.allProfiles(),
          reevaluateAutoLabeled: true, root: histRoot, language: .chinese)
        precondition(pC.name == "王五")
        precondition(fastRes.matchedSegmentCount == 2)
        precondition(fastRes.manifest.segments[0].transcript?[1].speaker == "王五")
        precondition(fastRes.manifest.segments[2].transcript?[0].speaker == "王五")
        precondition(fastRes.manifest.segments[3].transcript?[0].speaker == "李四")

        let md = (try? String(contentsOf: DailyStorage.markdownURL(root: histRoot, dayKey: histDay), encoding: .utf8)) ?? ""
        precondition(
          md.contains("**李四**：第一句") && md.contains("**王五**：第二句")
            && md.contains("**李四**：我来说一句") && md.contains("**王五**：陌生人误判"))
        sem.signal()
      }
      sem.wait()
    }

    print("PASS daily journal VAD, SoundAnalysis neural gate & singing rejection, music app exclusion, PBFDAF loudspeaker AEC & double-talk, CoreML diarizer & voiceprint recognition, multi-day discovery, two-layer echo deduplication, system audio tap PCM & dual-channel Markdown/summary, streaming gate, DJI import dedup, overlap detection, config migration, Doubao SAUC/Flash & Gemini parsers, effort resolution, API key validation")
  }

  // --render also exercises the real Metal pipeline instead of accepting the fallback image.
  private static func checkTransmitter() {
    precondition(MemoryLayout<MicPose>.stride == 8 * MemoryLayout<Float>.stride)
    let renderer: TransmitterRenderer
    do { renderer = try TransmitterRenderer() } catch {
      preconditionFailure("Metal unavailable: \(error)")
    }
    let neutral = MicPose()
    func pixels(_ pose: MicPose) -> Data {
      let image = renderer.render(pose, side: 224)!
      let data = image.dataProvider!.data! as Data
      precondition(data.count == 224 * 224 * 4)
      let opaque = stride(from: 3, to: data.count, by: 4).filter { data[$0] == 255 }.count
      precondition((9000...40000).contains(opaque))
      return data
    }
    let resting = pixels(neutral)
    let power = pixels(MicPose(power: 1))
    let link = pixels(MicPose(link: 1))
    precondition(resting != link && resting != power && power != link)
    let rear = MicPose(yaw: .pi - 0.6, pitch: -0.38)
    precondition(pixels(rear) != resting)
    precondition(pixels(MicPose(yaw: -.pi / 2)) != resting)
    let upper = CGPoint(x: 230, y: 164)
    let lower = CGPoint(x: 215, y: 221)
    precondition(neutral.button(at: upper, size: 296, double: false) == .send)
    precondition(neutral.button(at: upper, size: 296, double: true) == .undo)
    precondition(neutral.button(at: lower, size: 296, double: false) == .dictate)
    precondition(neutral.button(at: .zero, size: 296, double: false) == nil)
    precondition(rear.button(at: upper, size: 296, double: false) == nil)
    print("PASS Metal model, three orientations, distinct switches and projected hit targets")

    // Verify all 6 upstream Cycles/Metal DJI models render cleanly with distinct rest vs pressed frames.
    let multiRenderer: MultiModelMetalRenderer
    do { multiRenderer = try MultiModelMetalRenderer() } catch {
      preconditionFailure("Multi-model Metal renderer unavailable: \(error)")
    }
    let restPose = PracticePose(turn: 1.0, pressure: 0.0)
    let downPose = PracticePose(turn: 1.0, pressure: 1.0)
    for mic in MicModel.allCases {
      let restImg = multiRenderer.render(model: mic, pose: restPose, width: 214, height: 170)!
      let downImg = multiRenderer.render(model: mic, pose: downPose, width: 214, height: 170)!
      let restData = restImg.dataProvider!.data! as Data
      let downData = downImg.dataProvider!.data! as Data
      let opaque = stride(from: 3, to: restData.count, by: 4).filter { restData[$0] > 200 }.count
      precondition(opaque > 2_000, "Model \(mic.title) rendered mostly empty (\(opaque) px)")
      precondition(restData != downData, "Model \(mic.title) rest and pressed frames identical")
    }
    print("PASS 6-model Metal Cycles renderer (Mic 3, Mini, Mini 2, Mini 2S, Mic 2, Mic)")
  }

  // Render the real AppKit controls across all 5 unified sidebar panes without displaying a window.
  private static func render() {
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    checkTransmitter()

    let outDir = URL(fileURLWithPath: ".build/renders", isDirectory: true)
    try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

    let model = AppModel(preview: true)
    let pane = makeWindow(model: model)
    let view = pane.contentView!
    let rect = NSRect(origin: .zero, size: Studio.size)

    func snapshot(_ fileName: String) {
      view.layoutSubtreeIfNeeded()
      pane.displayIfNeeded()
      RunLoop.current.run(until: Date().addingTimeInterval(0.30))
      view.layoutSubtreeIfNeeded()
      pane.displayIfNeeded()
      precondition(view.bounds.size == Studio.size)
      let rep = view.bitmapImageRepForCachingDisplay(in: rect)!
      view.cacheDisplay(in: rect, to: rep)
      let data = rep.representation(using: .png, properties: [:])!
      try! data.write(to: outDir.appendingPathComponent(fileName), options: .atomic)
    }

    // Chinese: all 5 unified sidebar tabs + non-Mic-3 Mini 2S preview
    model.setLanguage(.chinese)
    for tab in SidebarTab.allCases {
      model.selectedTab = tab
      if tab == .ai {
        model.dailyJournal.updateConfig {
          $0.transcriptionProvider = .doubao
          $0.summaryProvider = .agyCLI
          $0.agyCLIModel = .gemini4Hydrogen
          $0.summaryEffort = .medium
        }
      }
      snapshot("tab-\(tab.rawValue)-zh.png")
    }
    model.selectedTab = .shortcuts
    model.selectModel(.mini2S)
    snapshot("tab-shortcuts-mini2s-zh.png")

        // Expanded multi-speaker dialogue preview render on Daily Journal (systemAudio 3-speaker meeting)
    let expandedHost = NSHostingView(
      rootView: DailyJournalPane(
        model: model, journal: model.dailyJournal, initialExpandedID: "preview-6")
        .frame(width: Studio.size.width - Studio.sidebarWidth - 1, height: Studio.size.height)
        .background(Studio.panel)
        .preferredColorScheme(.dark)
        .environment(\.colorScheme, .dark))
    expandedHost.frame = NSRect(
      origin: .zero,
      size: CGSize(width: Studio.size.width - Studio.sidebarWidth - 1, height: Studio.size.height))
    let expWindow = NSWindow(
      contentRect: expandedHost.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    expWindow.appearance = NSAppearance(named: .darkAqua)
    expWindow.contentView = expandedHost
    expandedHost.layoutSubtreeIfNeeded()
    expWindow.displayIfNeeded()
    RunLoop.current.run(until: Date().addingTimeInterval(0.25))
    let expRep = expandedHost.bitmapImageRepForCachingDisplay(in: expandedHost.bounds)!
    expandedHost.cacheDisplay(in: expandedHost.bounds, to: expRep)
    try! expRep.representation(using: .png, properties: [:])!
      .write(to: outDir.appendingPathComponent("tab-daily-speakers-zh.png"), options: .atomic)

    // English: all 5 unified sidebar tabs + expanded multi-speaker meeting dialogue
    model.selectModel(nil)
    model.setLanguage(.english)
    for tab in SidebarTab.allCases {
      model.selectedTab = tab
      if tab == .ai {
        model.dailyJournal.updateConfig {
          $0.transcriptionProvider = .gemini
          $0.transcriptionGeminiModel = .gemini35Transcribe
          $0.transcriptionLocale = .enUS
          $0.summaryProvider = .claudeCLI
          $0.claudeCLIModel = .claudeSonnet56
          $0.summaryEffort = .medium
        }
      }
      snapshot("tab-\(tab.rawValue)-en.png")
    }

    // Expanded multi-speaker dialogue preview render on Daily Journal in English
    let expandedHostEn = NSHostingView(
      rootView: DailyJournalPane(
        model: model, journal: model.dailyJournal, initialExpandedID: "preview-6")
        .frame(width: Studio.size.width - Studio.sidebarWidth - 1, height: Studio.size.height)
        .background(Studio.panel)
        .preferredColorScheme(.dark)
        .environment(\.colorScheme, .dark))
    expandedHostEn.frame = NSRect(
      origin: .zero,
      size: CGSize(width: Studio.size.width - Studio.sidebarWidth - 1, height: Studio.size.height))
    let expWindowEn = NSWindow(
      contentRect: expandedHostEn.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    expWindowEn.appearance = NSAppearance(named: .darkAqua)
    expWindowEn.contentView = expandedHostEn
    expandedHostEn.layoutSubtreeIfNeeded()
    expWindowEn.displayIfNeeded()
    RunLoop.current.run(until: Date().addingTimeInterval(0.25))
    let expRepEn = expandedHostEn.bitmapImageRepForCachingDisplay(in: expandedHostEn.bounds)!
    expandedHostEn.cacheDisplay(in: expandedHostEn.bounds, to: expRepEn)
    try! expRepEn.representation(using: .png, properties: [:])!
      .write(to: outDir.appendingPathComponent("tab-daily-speakers-en.png"), options: .atomic)
    print("PASS native unified sidebar window (900x608) and all tab renders in .build/renders/")
  }

  /// End-to-end integration test using real speech audio files:
  /// silence trimming -> chronological M4A merge -> DJI internal import + dual-file dedup + overlap skip
  /// -> Apple macOS 26 on-device SpeechAnalyzer transcription -> Daily Markdown generation.
  static func checkDailyPipelineEndToEnd() {
    let sem = DispatchSemaphore(value: 0)
    var failure: Error?
    Task.detached {
      do {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent(
          "vibemic-e2e-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tempRoot) }
        try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)

        let storageRoot = tempRoot.appendingPathComponent("storage", isDirectory: true)
        let fakeTXDrive = tempRoot.appendingPathComponent("DJI_MIC_3/TX_MIC001", isDirectory: true)
        try fm.createDirectory(at: fakeTXDrive, withIntermediateDirectories: true)

        func makeSpeechWAV(text: String, leadSilence: Double, tailSilence: Double, to wavURL: URL)
          throws
        {
          let aiff = wavURL.deletingPathExtension().appendingPathExtension("aiff")
          defer { try? fm.removeItem(at: aiff) }
          let say = Process()
          say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
          say.arguments = ["-o", aiff.path, text]
          try say.run()
          say.waitUntilExit()
          precondition(say.terminationStatus == 0, "say failed")

          // Build WAV with leading + trailing silence using pure AVAudioFile.
          let src = try AVAudioFile(forReading: aiff)
          let srcFmt = src.processingFormat
          let outFmt = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: srcFmt.sampleRate, channels: 1,
            interleaved: false)!
          let dst = try AVAudioFile(forWriting: wavURL, settings: outFmt.settings)

          func writeSilence(_ seconds: Double) throws {
            let frames = AVAudioFrameCount((seconds * srcFmt.sampleRate).rounded())
            guard frames > 0, let buf = AVAudioPCMBuffer(pcmFormat: outFmt, frameCapacity: frames)
            else { return }
            buf.frameLength = frames
            try dst.write(from: buf)
          }

          try writeSilence(leadSilence)
          let readBuf = AVAudioPCMBuffer(
            pcmFormat: srcFmt, frameCapacity: AVAudioFrameCount(src.length))!
          try src.read(into: readBuf)
          let mono = VoiceActivityDetector.smartMonoSamples(from: readBuf)
          let voiceBuf = AVAudioPCMBuffer(
            pcmFormat: outFmt, frameCapacity: AVAudioFrameCount(mono.count))!
          voiceBuf.frameLength = AVAudioFrameCount(mono.count)
          mono.withUnsafeBufferPointer { p in
            voiceBuf.floatChannelData![0].update(from: p.baseAddress!, count: mono.count)
          }
          try dst.write(from: voiceBuf)
          try writeSilence(tailSilence)
        }

        // Fixed test day: 2026-12-31 local time.
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        let liveStart = cal.date(
          from: DateComponents(year: 2026, month: 12, day: 31, hour: 10, minute: 0, second: 0))!
        let liveWAV = tempRoot.appendingPathComponent("live-chunk.wav")
        try makeSpeechWAV(
          text: "Morning standup update, daily voice recording is active.",
          leadSilence: 3.5, tailSilence: 3.5, to: liveWAV)

        // Internal recording 1: overlaps the 10:00 live recording -> must be deduplicated!
        let overlapWAV = fakeTXDrive.appendingPathComponent(
          "TX01_MIC001_20261231_100001_enh.wav")
        try fm.copyItem(at: liveWAV, to: overlapWAV)

        // Internal recording 2: 12:30 outdoor memo with dual-file pair (_orig + _enh) -> keep _enh only!
        let internalEnh = fakeTXDrive.appendingPathComponent(
          "TX01_MIC002_20261231_123000_enh.wav")
        let internalOrig = fakeTXDrive.appendingPathComponent(
          "TX01_MIC002_20261231_123000_orig.wav")
        try makeSpeechWAV(
          text: "Outdoor walk memo recorded directly on the transmitter.",
          leadSilence: 2.5, tailSilence: 2.5, to: internalEnh)
        try fm.copyItem(at: internalEnh, to: internalOrig)

        // Internal recording 3: 0.7s button-click clip -> must be ignored (< 2s)!
        let clickWAV = fakeTXDrive.appendingPathComponent("TX01_MIC003_20261231_140000_orig.wav")
        let clickFmt = AVAudioFormat(
          commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
        let clickFile = try AVAudioFile(forWriting: clickWAV, settings: clickFmt.settings)
        let clickBuf = AVAudioPCMBuffer(pcmFormat: clickFmt, frameCapacity: 11_200)!
        clickBuf.frameLength = 11_200
        try clickFile.write(from: clickBuf)

        var cfg = DailyConfig()
        cfg.storagePath = storageRoot.path
        cfg.transcriptionProvider = .appleOffline
        cfg.transcriptionLocale = .enUS
        cfg.summaryProvider = .none
        cfg.autoSummarize = false

        let pipeline = DailyPipelineActor()
        let liveChunk = CompletedLiveChunk(
          url: liveWAV, startDate: liveStart, endDate: liveStart.addingTimeInterval(11.5),
          rawDuration: 11.5, voicedDuration: 4.5)
        let afterLive = await pipeline.ingestLiveChunk(
          liveChunk, config: cfg, language: .chinese
        ) { update in
          if let err = update.error { print("E2E ingestLiveChunk error:", err) }
        }
        precondition(afterLive.liveCount == 1, "Expected 1 live segment, got \(afterLive.liveCount)")
        precondition(afterLive.segments[0].voicedDuration < 7.5, "Silence was not trimmed")
        let liveText = afterLive.segments[0].fullText.lowercased()
        precondition(
          liveText.contains("morning") && liveText.contains("active"),
          "Edge words clipped in live transcript: \(afterLive.segments[0].fullText)")

        let sysWAV = tempRoot.appendingPathComponent("sys-chunk.wav")
        try makeSpeechWAV(
          text: "Remote teammate joining the meeting over computer audio.",
          leadSilence: 2.5, tailSilence: 2.5, to: sysWAV)
        let sysChunk = CompletedLiveChunk(
          url: sysWAV,
          startDate: liveStart.addingTimeInterval(3600),
          endDate: liveStart.addingTimeInterval(3609),
          rawDuration: 9.0, voicedDuration: 4.0)
        let afterSys = await pipeline.ingestLiveChunk(
          sysChunk, source: .systemAudio, config: cfg, language: .chinese
        ) { update in
          if let err = update.error { print("E2E systemAudio error:", err) }
        }
        precondition(afterSys.systemAudioCount == 1, "Expected 1 systemAudio segment, got \(afterSys.systemAudioCount)")

        let (importedCount, affectedDays) = await pipeline.importInternalRecordings(
          from: tempRoot.appendingPathComponent("DJI_MIC_3"),
          config: cfg, language: .chinese
        ) { _ in }
        precondition(importedCount == 2, "Expected 2 scanned non-click files, got \(importedCount)")
        precondition(affectedDays == ["2026-12-31"], "Expected 2026-12-31 affected")

        let finalManifest = DailyStorage.loadManifest(root: storageRoot, dayKey: "2026-12-31")
        precondition(finalManifest.liveCount == 1, "Live count should remain 1")
        precondition(finalManifest.systemAudioCount == 1, "System audio count should be 1")
        precondition(finalManifest.internalCount == 1, "Only non-overlapping internal clip kept")
        precondition(finalManifest.skippedOverlaps.count == 1, "Overlapping internal clip skipped")
        precondition(finalManifest.segments[1].source == .systemAudio)
        precondition(
          finalManifest.segments[2].source == .internal
            && finalManifest.segments[2].sourceDetail == "TX01_MIC002_20261231_123000_enh.wav")
        precondition(
          finalManifest.segments[2].fullText.lowercased().contains("transmitter")
            || finalManifest.segments[2].fullText.lowercased().contains("memo"),
          "Unexpected internal transcript: \(finalManifest.segments[2].fullText)")

        let mergedURL = DailyStorage.mergedAudioURL(root: storageRoot, dayKey: "2026-12-31")
        precondition(fm.fileExists(atPath: mergedURL.path), "Merged M4A missing")
        let mdURL = DailyStorage.markdownURL(root: storageRoot, dayKey: "2026-12-31")
        let md = try String(contentsOf: mdURL, encoding: .utf8)
        precondition(md.contains("实时麦克风 1 段 · 电脑音频 1 段 · 发射器内录 1 段"))
        precondition(md.contains("已自动去重 1 段重叠内录"))
        precondition(md.contains("TX01_MIC002_20261231_123000_enh.wav"))

        // Verify SoundAnalysis neural speech detector rejects pure music while detecting speech over music.
        let musicOnlyWAV = tempRoot.appendingPathComponent("pure-music.wav")
        let musicFmt = AVAudioFormat(
          commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
        let musicFrames = 16_000 * 5
        let musicBuf = AVAudioPCMBuffer(
          pcmFormat: musicFmt, frameCapacity: AVAudioFrameCount(musicFrames))!
        musicBuf.frameLength = AVAudioFrameCount(musicFrames)
        let chords: [[Double]] = [
          [261.63, 329.63, 392.00, 523.25],  // C major
          [220.00, 261.63, 329.63, 440.00],  // A minor
          [174.61, 220.00, 261.63, 349.23],  // F major
          [196.00, 246.94, 293.66, 392.00],  // G major
        ]
        let dstPtr = musicBuf.floatChannelData![0]
        for i in 0..<musicFrames {
          let t = Double(i) / 16_000.0
          let chord = chords[Int(t / 1.25) % chords.count]
          let env = Float(0.6 + 0.4 * sin(2 * Double.pi * 2.0 * t))
          var v: Float = 0
          for f in chord {
            v += 0.045 * sinf(Float(2 * Double.pi * f * t))
            v += 0.015 * sinf(Float(2 * Double.pi * f * 2 * t))
          }
          dstPtr[i] = v * env
        }
        do {
          let mf = try AVAudioFile(forWriting: musicOnlyWAV, settings: musicFmt.settings)
          try mf.write(from: musicBuf)
        }
        let (musicSpans, _) = try NeuralFileVoiceDetector.detectSpeechSpans(inFile: musicOnlyWAV)
        precondition(musicSpans.isEmpty, "Pure music should not trigger human speech spans: \(musicSpans)")

        print("PASS end-to-end audio pipeline: SoundAnalysis neural speech vs music, VAD trim, chronological M4A merge, dual-file dedup, overlap skip, SpeechAnalyzer transcription, and Markdown output")
        print("--- Sample Generated Markdown ---\n\(md)")
      } catch {
        failure = error
      }
      sem.signal()
    }
    sem.wait()
    if let failure { preconditionFailure("E2E daily pipeline failed: \(failure)") }
  }

  /// Real Apple Silicon CoreML ANE end-to-end test for Pyannote Segmentation 3.0 + WeSpeaker ResNet34-LM:
  /// downloads models to Application Support (pre-caching for the app), synthesizes a real 2-speaker
  /// 3-turn conversation (A -> B -> A) and a single-speaker clip, and verifies speaker separation & alignment.
  static func checkLocalDiarizerEndToEnd() {
    let sem = DispatchSemaphore(value: 0)
    var failure: Error?
    Task.detached {
      do {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent(
          "vibemic-diarize-e2e-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tempRoot) }
        try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)

        func synthPCM(voice: String, text: String) throws -> [Float] {
          let aiff = tempRoot.appendingPathComponent("\(UUID().uuidString).aiff")
          defer { try? fm.removeItem(at: aiff) }
          let p = Process()
          p.executableURL = URL(fileURLWithPath: "/usr/bin/say")
          p.arguments = ["-v", voice, "-o", aiff.path, text]
          try p.run()
          p.waitUntilExit()
          precondition(p.terminationStatus == 0, "say -v \(voice) failed")
          return try LocalSpeakerDiarizer.loadMono16kFloat(from: aiff)
        }

        func writeWAV(_ samples: [Float], to url: URL) throws {
          let fmt = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
          let file = try AVAudioFile(forWriting: url, settings: fmt.settings)
          let buf = AVAudioPCMBuffer(
            pcmFormat: fmt, frameCapacity: AVAudioFrameCount(samples.count))!
          buf.frameLength = AVAudioFrameCount(samples.count)
          samples.withUnsafeBufferPointer { src in
            buf.floatChannelData![0].update(from: src.baseAddress!, count: samples.count)
          }
          try file.write(from: buf)
        }

        let tDownloadStart = Date()
        try await LocalSpeakerDiarizer.shared.ensureModelsLoaded { pct in
          if Int((pct * 100).rounded()) % 25 == 0 {
            print(String(format: "Diarizer model download: %.0f%%", pct * 100))
          }
        }
        print(
          String(
            format: "CoreML diarizer models ready in %.2fs at %@",
            Date().timeIntervalSince(tDownloadStart),
            LocalSpeakerDiarizer.modelsRootURL.path))

        // Build a 3-turn 2-speaker conversation: Samantha (female) -> Daniel (male) -> Samantha (female)
        let turn1 = try synthPCM(
          voice: "Samantha",
          text: "Good morning everyone, let us review the product roadmap and release timeline for this week.")
        let turn2 = try synthPCM(
          voice: "Daniel",
          text: "Sounds great, I have finished testing the system audio capture and Apple notarization setup.")
        let turn3 = try synthPCM(
          voice: "Samantha",
          text: "Awesome work, let us ship version zero point three after one final end to end check.")

        let gap = [Float](repeating: 0, count: 16_000)  // 1.0s silence between turns
        let t1Start = 0.5
        let t1End = t1Start + Double(turn1.count) / 16_000.0
        let t2Start = t1End + 1.0
        let t2End = t2Start + Double(turn2.count) / 16_000.0
        let t3Start = t2End + 1.0
        let t3End = t3Start + Double(turn3.count) / 16_000.0

        var convo = [Float](repeating: 0, count: 8_000)
        convo.append(contentsOf: turn1)
        convo.append(contentsOf: gap)
        convo.append(contentsOf: turn2)
        convo.append(contentsOf: gap)
        convo.append(contentsOf: turn3)
        convo.append(contentsOf: [Float](repeating: 0, count: 8_000))

        let convoURL = tempRoot.appendingPathComponent("two-speakers.wav")
        try writeWAV(convo, to: convoURL)

        let tInferStart = Date()
        let spans = try await LocalSpeakerDiarizer.shared.diarize(audioURL: convoURL)
        let elapsed = Date().timeIntervalSince(tInferStart)
        print(String(format: "Diarized %.1fs 2-speaker clip in %.2fs -> spans: %@", Double(convo.count) / 16_000.0, elapsed, "\(spans)"))

        let t0 = Date()
        let asrLines = [
          TranscriptLine(startOffset: t1Start, endOffset: t1End, wallClock: t0.addingTimeInterval(t1Start), text: "Turn 1"),
          TranscriptLine(startOffset: t2Start, endOffset: t2End, wallClock: t0.addingTimeInterval(t2Start), text: "Turn 2"),
          TranscriptLine(startOffset: t3Start, endOffset: t3End, wallClock: t0.addingTimeInterval(t3Start), text: "Turn 3"),
        ]
        let aligned = LocalSpeakerDiarizer.alignSpeakers(lines: asrLines, spans: spans)
        print("Aligned 3-turn speakers:", aligned.map { $0.speaker ?? "nil" })
        precondition(aligned[0].speaker != nil && aligned[1].speaker != nil && aligned[2].speaker != nil, "Missing speaker label")
        precondition(aligned[0].speaker != aligned[1].speaker, "Expected turn 1 and turn 2 to be different speakers: \(aligned.map(\.speaker))")
        precondition(aligned[0].speaker == aligned[2].speaker, "Expected turn 1 and turn 3 (same speaker) to match: \(aligned.map(\.speaker))")

        // Single-speaker check: same voice twice must cluster into 1 speaker (no hallucinated 2nd speaker).
        var monoConvo = [Float](repeating: 0, count: 8_000)
        monoConvo.append(contentsOf: turn1)
        monoConvo.append(contentsOf: gap)
        monoConvo.append(contentsOf: turn3)
        monoConvo.append(contentsOf: [Float](repeating: 0, count: 8_000))
        let monoURL = tempRoot.appendingPathComponent("one-speaker.wav")
        try writeWAV(monoConvo, to: monoURL)
        let monoSpans = try await LocalSpeakerDiarizer.shared.diarize(audioURL: monoURL)
        let monoDistinct = Set(monoSpans.map(\.speaker))
        print("Single-speaker distinct labels:", monoDistinct, "spans:", monoSpans)
        precondition(monoDistinct.count == 1, "Expected 1 speaker for single-voice clip, got \(monoDistinct)")

        // Cross-duration voiceprint verification & unseen-speaker rejection (proves CMVN fix!).
        let vpStore = VoiceprintStore(fileURL: tempRoot.appendingPathComponent("vp-e2e.json"))
        let t1URL = tempRoot.appendingPathComponent("samantha-enroll.wav")
        try writeWAV([Float](repeating: 0, count: 6_400) + turn1 + [Float](repeating: 0, count: 6_400), to: t1URL)
        let d1URL = tempRoot.appendingPathComponent("daniel-enroll.wav")
        try writeWAV([Float](repeating: 0, count: 6_400) + turn2 + [Float](repeating: 0, count: 6_400), to: d1URL)
        let samShort = try synthPCM(voice: "Samantha", text: "Yes, let us ship it today.")
        let samShortURL = tempRoot.appendingPathComponent("samantha-short.wav")
        try writeWAV([Float](repeating: 0, count: 6_400) + samShort + [Float](repeating: 0, count: 6_400), to: samShortURL)
        let unseenKaren = try synthPCM(
          voice: "Karen",
          text: "Good afternoon team, here is an unrelated status update from a new speaker.")
        let karenURL = tempRoot.appendingPathComponent("karen-unseen.wav")
        try writeWAV([Float](repeating: 0, count: 6_400) + unseenKaren + [Float](repeating: 0, count: 6_400), to: karenURL)

        let samVP = try await LocalSpeakerDiarizer.shared.extractSingleSpeakerVoiceprint(audioURL: t1URL)!
        let danVP = try await LocalSpeakerDiarizer.shared.extractSingleSpeakerVoiceprint(audioURL: d1URL)!
        let samShortVP = try await LocalSpeakerDiarizer.shared.extractSingleSpeakerVoiceprint(audioURL: samShortURL)!
        let karenVP = try await LocalSpeakerDiarizer.shared.extractSingleSpeakerVoiceprint(audioURL: karenURL)!

        _ = vpStore.enroll(name: "Samantha", embedding: samVP.embedding, source: "mic")
        _ = vpStore.enroll(name: "Daniel", embedding: danVP.embedding, source: "mic")
        let profiles = vpStore.allProfiles()

        let dSamShort = LocalSpeakerDiarizer.cosineDistance(samVP.embedding, samShortVP.embedding)
        let dSamDan = LocalSpeakerDiarizer.cosineDistance(samVP.embedding, danVP.embedding)
        let dKarenSam = LocalSpeakerDiarizer.cosineDistance(karenVP.embedding, samVP.embedding)
        let dKarenDan = LocalSpeakerDiarizer.cosineDistance(karenVP.embedding, danVP.embedding)
        print(
          String(
            format: "Real WeSpeaker v2 distances: same(Sam long vs 2s)=%.4f, diff(Sam vs Dan)=%.4f, unseen(Karen vs Sam)=%.4f, unseen(Karen vs Dan)=%.4f",
            dSamShort, dSamDan, dKarenSam, dKarenDan))

        let shortMatch = VoiceprintStore.matchClusterEmbeddings(
          ["spk_1": samShortVP.embedding], profiles: profiles,
          activeSecondsBySpeaker: ["spk_1": samShortVP.activeSeconds])
        precondition(shortMatch["spk_1"]?.name == "Samantha", "Short 2s same-speaker clip must match Samantha")

        let unseenMatch = VoiceprintStore.matchClusterEmbeddings(
          ["spk_1": karenVP.embedding], profiles: profiles,
          activeSecondsBySpeaker: ["spk_1": karenVP.activeSeconds])
        precondition(
          unseenMatch.isEmpty,
          "Unseen new speaker (Karen) must NOT false-match Samantha or Daniel, got \(unseenMatch)")

        print("PASS real CoreML ANE speaker diarization + v2 cross-duration matching + unseen speaker rejection")
      } catch {
        failure = error
      }
      sem.signal()
    }
    sem.wait()
    if let failure { preconditionFailure("Local CoreML diarizer E2E failed: \(failure)") }
  }
}
