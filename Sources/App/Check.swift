import AppKit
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

    precondition(UpdateVersion("0.2.0")! < UpdateVersion("0.2.1")!)
    precondition(UpdateVersion("v0.2.9")! < UpdateVersion("v0.10.0")!)
    precondition(UpdateVersion("mic3-v0.2.0")! == UpdateVersion("0.2.0")!)
    precondition(UpdateVersion("v0.2.1-beta.1")! < UpdateVersion("v0.2.1")!)
    let armZip = ReleaseAsset(
      name: "Vibe-Mic-3-0.2.1-macOS-arm64.zip",
      browserDownloadURL: URL(string: "https://example.com/arm64.zip")!, size: 1024)
    let x64Zip = ReleaseAsset(
      name: "Vibe-Mic-3-0.2.1-macOS-x86_64.zip",
      browserDownloadURL: URL(string: "https://example.com/x64.zip")!, size: 1024)
    let dmg = ReleaseAsset(
      name: "Vibe-Mic-3-0.2.1-macOS-arm64.dmg",
      browserDownloadURL: URL(string: "https://example.com/arm64.dmg")!, size: 1024)
    precondition(Updater.selectAsset(from: [dmg, x64Zip, armZip], arch: "arm64") == armZip)
    precondition(Updater.selectAsset(from: [dmg, x64Zip, armZip], arch: "x86_64") == x64Zip)
    precondition(
      Updater.tag(fromReleaseURL: URL(string: "https://github.com/DottChen/dji-vibe-mic/releases/tag/v0.2.3")!)
        == "v0.2.3")
    precondition(
      Updater.tag(fromReleaseURL: URL(string: "https://github.com/DottChen/dji-vibe-mic/releases")!) == nil)
    print(
      "PASS focus, modifiers, text roles, secure fields, Return, Fn timing, action routing, expiry, preview isolation"
    )
    checkDevice()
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
    print("PASS connection faults, battery levels and input switching")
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
  }

  // Render the real AppKit controls, without displaying a window or capturing the desktop.
  private static func render() {
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    checkTransmitter()
    let model = AppModel(preview: true)
    let pane = makeWindow(model: model)
    let view = pane.contentView!
    let rect = NSRect(origin: .zero, size: Studio.size)
    for language in AppLanguage.allCases {
      model.setLanguage(language)
      view.layoutSubtreeIfNeeded()
      pane.displayIfNeeded()
      RunLoop.current.run(until: Date().addingTimeInterval(0.25))
      view.layoutSubtreeIfNeeded()
      precondition(view.bounds.size == Studio.size)
      let rep = view.bitmapImageRepForCachingDisplay(in: rect)!
      view.cacheDisplay(in: rect, to: rep)
      let data = rep.representation(using: .png, properties: [:])!
      let url = URL(fileURLWithPath: language == .chinese ? "preview-zh.png" : "preview-en.png")
      try! data.write(to: url, options: .atomic)
      let details = NSHostingView(rootView: DeviceDetails(model: model).background(Studio.panel))
      details.frame = NSRect(origin: .zero, size: details.fittingSize)
      details.layoutSubtreeIfNeeded()
      let sheet = details.bitmapImageRepForCachingDisplay(in: details.bounds)!
      details.cacheDisplay(in: details.bounds, to: sheet)
      try! sheet.representation(using: .png, properties: [:])!.write(
        to: URL(fileURLWithPath: "details-\(language.id).png"), options: .atomic)
    }
    print("PASS native window size and both preview renders")
  }
}
