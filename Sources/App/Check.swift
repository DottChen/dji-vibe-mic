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
    print(
      "PASS focus, modifiers, text roles, secure fields, Return, Fn timing, action routing, expiry, preview isolation"
    )
    if CommandLine.arguments.contains("--render") { render() }
  }

  // Render the real AppKit controls, without displaying a window or capturing the desktop.
  private static func render() {
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    for dark in [false, true] {
      let view = NSHostingView(rootView: SettingsView(model: AppModel(preview: true)))
      let rect = NSRect(x: 0, y: 0, width: 560, height: 580)
      let pane = NSWindow(
        contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
      pane.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
      pane.contentView = view
      view.frame = rect
      view.layoutSubtreeIfNeeded()
      pane.displayIfNeeded()
      let rep = view.bitmapImageRepForCachingDisplay(in: rect)!
      view.cacheDisplay(in: rect, to: rep)
      let data = rep.representation(using: .png, properties: [:])!
      let url = URL(fileURLWithPath: dark ? "preview-dark.png" : "preview.png")
      try! data.write(to: url, options: .atomic)
    }
  }
}
