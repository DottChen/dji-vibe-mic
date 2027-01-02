import AppKit
import RemoteCore
import SwiftUI

/// Physical keyboard keycap shortcut recorder (individual keycap blocks inspired by Misakago/dji-vibe-mic).
struct ShortcutRecorder: NSViewRepresentable {
  let shortcut: Shortcut
  let language: AppLanguage
  var lit = false
  let onChange: (Shortcut) -> Bool
  let onRecording: (Bool) -> Void

  func makeNSView(context: Context) -> RecorderButton {
    let button = RecorderButton(frame: .zero)
    button.isBordered = false
    button.focusRingType = .exterior
    button.target = button
    button.action = #selector(RecorderButton.toggleRecording)
    button.setContentHuggingPriority(.required, for: .horizontal)
    return button
  }

  func updateNSView(_ button: RecorderButton, context: Context) {
    button.config = self
    button.isEnabled = context.environment.isEnabled
    if !button.isEnabled { button.stop() }
    button.updateLabel()
  }

  static func dismantleNSView(_ button: RecorderButton, coordinator: ()) { button.stop() }

  final class RecorderButton: NSButton {
    var config: ShortcutRecorder?
    private struct PendingTap {
      let key: CGKeyCode
      let shortcut: Shortcut
      let timer: DispatchWorkItem
    }
    private static let doubleTapWindow: TimeInterval = 0.42
    private var monitor: Any?
    private var cgTap: CFMachPort?
    private var cgRunLoopSource: CFRunLoopSource?
    private var heldSided: SidedModifiers = []
    private var peakSided: SidedModifiers = []
    private var chordAborted = false
    private var pendingTap: PendingTap?
    private var doubleTapCandidate: CGKeyCode?
    private enum Issue { case missingModifier, conflict }
    private var issue: Issue?

    private var isRecording: Bool { monitor != nil || cgTap != nil }

    deinit {
      MainActor.assumeIsolated {
        tearDownMonitors()
      }
    }

    override var acceptsFirstResponder: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: 196, height: 30) }

    override func drawFocusRingMask() {
      NSBezierPath(
        roundedRect: bounds, xRadius: Studio.Radius.control, yRadius: Studio.Radius.control
      ).fill()
    }

    override func draw(_ dirtyRect: NSRect) {
      guard let config else { return }
      if isRecording {
        drawRecordingState()
      } else {
        drawKeycapBlocks(config.shortcut.keycaps(in: config.language), lit: config.lit)
      }
    }

    private func drawRecordingState() {
      let rect = bounds.insetBy(dx: 0.75, dy: 1.0)
      let path = NSBezierPath(
        roundedRect: rect, xRadius: Studio.Radius.control, yRadius: Studio.Radius.control)
      NSColor(srgbRed: 0.110, green: 0.188, blue: 0.290, alpha: 1).setFill()
      path.fill()
      let stroke =
        issue != nil
        ? NSColor(srgbRed: 0.941, green: 0.643, blue: 0.294, alpha: 1)
        : NSColor(srgbRed: 0.294, green: 0.592, blue: 0.973, alpha: 1)
      stroke.setStroke()
      path.lineWidth = 1.4
      path.stroke()

      let label = title as NSString
      let font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
      let attrs: [NSAttributedString.Key: Any] = [
        .font: font,
        .foregroundColor: issue != nil
          ? NSColor(srgbRed: 0.957, green: 0.761, blue: 0.502, alpha: 1)
          : NSColor(srgbRed: 0.361, green: 0.643, blue: 1.0, alpha: 1),
      ]
      let size = label.size(withAttributes: attrs)
      let pt = NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2)
      label.draw(at: pt, withAttributes: attrs)
    }

    private func drawKeycapBlocks(_ caps: [String], lit: Bool) {
      guard !caps.isEmpty else { return }
      let capH: CGFloat = 27
      let depthOffset: CGFloat = 1.5
      let gap: CGFloat = 4
      let radius: CGFloat = Studio.Radius.control
      let pressedShift: CGFloat = isHighlighted ? (isFlipped ? 1 : -1) : 0
      let disabled = !isEnabled

      func capWidth(_ key: String) -> CGFloat {
        if key.count == 1 { return 28 }
        if key.count == 2 { return 34 }
        return max(38, CGFloat(key.count) * 8 + 14)
      }

      let rawWidths = caps.map(capWidth)
      let rawTotal = rawWidths.reduce(0, +) + gap * CGFloat(max(0, caps.count - 1))
      let available = max(1, bounds.width - 2)
      let scaleX = min(1, available / max(1, rawTotal))
      let scaledTotal = rawTotal * scaleX

      // Right-align keycap group cleanly next to the row toggle switch.
      var x = bounds.maxX - scaledTotal
      let topY = round((bounds.height - (capH + depthOffset)) / 2)

      let depthColor = NSColor(srgbRed: 0.078, green: 0.082, blue: 0.098, alpha: disabled ? 0.30 : 0.88)
      let faceFill =
        disabled
        ? NSColor(srgbRed: 0.149, green: 0.157, blue: 0.184, alpha: 1)
        : lit
          ? NSColor(srgbRed: 0.110, green: 0.188, blue: 0.290, alpha: 1)
          : NSColor(srgbRed: 0.180, green: 0.188, blue: 0.220, alpha: 1)
      let borderColor =
        disabled
        ? NSColor(srgbRed: 0.204, green: 0.212, blue: 0.251, alpha: 1)
        : lit
          ? NSColor(srgbRed: 0.294, green: 0.592, blue: 0.973, alpha: 1)
          : NSColor(srgbRed: 0.267, green: 0.278, blue: 0.329, alpha: 1)
      let textColor =
        disabled
        ? NSColor(srgbRed: 0.357, green: 0.373, blue: 0.420, alpha: 1)
        : lit
          ? NSColor(srgbRed: 0.361, green: 0.643, blue: 1.0, alpha: 1)
          : NSColor(srgbRed: 0.949, green: 0.953, blue: 0.961, alpha: 1)

      for (idx, key) in caps.enumerated() {
        let kw = rawWidths[idx] * scaleX
        // Bottom keycap depth lip
        let depthRect = NSRect(
          x: x, y: isFlipped ? topY + depthOffset : topY,
          width: kw, height: capH)
        let depthPath = NSBezierPath(roundedRect: depthRect, xRadius: radius, yRadius: radius)
        depthColor.setFill()
        depthPath.fill()

        // Raised tactile keycap face
        let faceY = (isFlipped ? topY : topY + depthOffset) + pressedShift
        let faceRect = NSRect(x: x, y: faceY, width: kw, height: capH).insetBy(dx: 0.5, dy: 0.5)
        let facePath = NSBezierPath(
          roundedRect: faceRect, xRadius: radius - 0.5, yRadius: radius - 0.5)
        faceFill.setFill()
        facePath.fill()
        borderColor.setStroke()
        facePath.lineWidth = lit ? 1.25 : 1.0
        facePath.stroke()

        let baseSize: CGFloat = key.count > 1 ? 11.5 : 13
        let roundedDesc = NSFont.systemFont(ofSize: baseSize, weight: .medium)
          .fontDescriptor.withDesign(.rounded)
        let font =
          roundedDesc.flatMap { NSFont(descriptor: $0, size: baseSize) }
          ?? NSFont.systemFont(ofSize: baseSize, weight: .medium)
        let attrs: [NSAttributedString.Key: Any] = [
          .font: font,
          .foregroundColor: textColor,
        ]
        let nsKey = key as NSString
        let textSize = nsKey.size(withAttributes: attrs)
        let tx = faceRect.midX - textSize.width / 2
        let ty = faceRect.midY - textSize.height / 2
        nsKey.draw(at: NSPoint(x: tx, y: ty), withAttributes: attrs)

        x += kw + gap * scaleX
      }
    }

    func updateLabel() {
      guard let config else { return }
      let language = config.language
      if isRecording {
        if let issue {
          title =
            switch issue {
            case .missingModifier: language.text("字母/数字键请搭配修饰键", "Add modifier key")
            case .conflict: language.text("快捷键已占用", "Already used")
            }
        } else if let pending = pendingTap {
          let cap = pending.shortcut.keycaps(in: language).joined()
          title = language.text("\(cap) · 再按一次双击", "\(cap) · tap again (×2)")
        } else if let candidate = doubleTapCandidate, !heldSided.isEmpty {
          let cap = Shortcut(candidate).keycaps(in: language).joined()
          title = "\(cap) \(cap)…"
        } else if !heldSided.isEmpty {
          let preview = liveSidedPreview(heldSided, in: language)
          title = preview + "…"
        } else {
          title = language.text("按下快捷键…", "Press keys…")
        }
        setAccessibilityLabel(title)
        toolTip = language.text("按 Esc 取消录制", "Press Esc to cancel.")
      } else {
        title = config.shortcut.keycaps(in: language).joined()
        let spoken = config.shortcut.spoken(in: language)
        setAccessibilityLabel(
          language.text("修改快捷键，当前为\(spoken)", "Change shortcut, currently \(spoken)"))
        toolTip = language.text(
          "点按后录入任意快捷键：支持区分左/右 ⌘⌥⌃⇧、Fn、功能键、数字键、组合键，以及双击修饰键或 F 键",
          "Click to record any shortcut: supports Left/Right ⌘⌥⌃⇧, Fn, F-keys, numbers, combos, and double-tap modifiers or F-keys.")
      }
      setAccessibilityHelp(toolTip)
      needsDisplay = true
    }

    private func liveSidedPreview(_ sided: SidedModifiers, in language: AppLanguage) -> String {
      sided.activeSpecs.map { spec in
        if spec.bit == .fn { return "fn" }
        let side = spec.isRight ? language.text("右", "R") : language.text("左", "L")
        let sym: String
        switch spec.keyCode {
        case 54, 55: sym = "⌘"
        case 56, 60: sym = "⇧"
        case 58, 61: sym = "⌥"
        default: sym = "⌃"
        }
        return side + sym
      }.joined(separator: " ")
    }

    @objc func toggleRecording() {
      if isRecording {
        stop()
        return
      }
      guard let window, window.isKeyWindow, window.makeFirstResponder(self) else { return }

      // Install a head-insert CGEventTap (trying .cghidEventTap first so macOS WindowServer symbolic
      // hotkeys like ⌘Space Spotlight & ⌃Space Input Switcher cannot swallow Space before we see it,
      // then falling back to .cgSessionEventTap and finally NSEvent local monitor).
      let mask =
        (CGEventMask(1) << CGEventType.keyDown.rawValue)
        | (CGEventMask(1) << CGEventType.keyUp.rawValue)
        | (CGEventMask(1) << CGEventType.flagsChanged.rawValue)
      let userInfo = Unmanaged.passUnretained(self).toOpaque()
      let tapLocations: [CGEventTapLocation] = [.cghidEventTap, .cgSessionEventTap]
      for location in tapLocations {
        if let tap = CGEvent.tapCreate(
          tap: location,
          place: .headInsertEventTap,
          options: .defaultTap,
          eventsOfInterest: mask,
          callback: { _, type, event, refcon in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            let button = Unmanaged<RecorderButton>.fromOpaque(refcon).takeUnretainedValue()
            return MainActor.assumeIsolated {
              button.handleTapEvent(type: type, event: event)
            }
          },
          userInfo: userInfo)
        {
          let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
          CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
          CGEvent.tapEnable(tap: tap, enable: true)
          cgTap = tap
          cgRunLoopSource = source
          break
        }
      }

      // When CGEventTap is active, the local monitor only watches mouse clicks to cancel on click-away.
      // When CGEventTap is unavailable (e.g. before Accessibility permission), it captures keys too.
      let localMask: NSEvent.EventTypeMask =
        cgTap != nil
        ? [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        : [.keyDown, .flagsChanged, .leftMouseDown, .rightMouseDown, .otherMouseDown]
      monitor = NSEvent.addLocalMonitorForEvents(matching: localMask) { [weak self] event in
        guard let self, self.isRecording else { return event }
        guard let window = self.window, window.isKeyWindow,
          window.firstResponder === self, event.window === window
        else {
          self.stop()
          return event
        }
        if event.type == .keyDown || event.type == .flagsChanged {
          self.record(event)
          return nil
        }
        if event.type != .leftMouseDown
          || !self.bounds.contains(self.convert(event.locationInWindow, from: nil))
        {
          self.stop()
        }
        return event
      }
      guard isRecording else { return }
      NotificationCenter.default.addObserver(
        self, selector: #selector(windowResigned(_:)), name: NSWindow.didResignKeyNotification,
        object: window)
      updateLabel()
      config?.onRecording(true)
    }

    private func handleTapEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
      if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        if let tap = cgTap { CGEvent.tapEnable(tap: tap, enable: true) }
        return Unmanaged.passUnretained(event)
      }
      guard let window, window.isKeyWindow, window.firstResponder === self else {
        stop()
        return Unmanaged.passUnretained(event)
      }
      if type == .keyUp {
        // Swallow keyUp while actively recording so captured combos (e.g. ⌃Space / ⌘Space / fn+Space)
        // never leak an orphaned Space keyUp to macOS or foreground apps.
        return nil
      }
      guard type == .keyDown || type == .flagsChanged else {
        return Unmanaged.passUnretained(event)
      }
      let keyCode = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
      let rawFlags = event.flags.rawValue
      let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
      recordRaw(isKeyDown: type == .keyDown, keyCode: keyCode, rawFlags: rawFlags, isRepeat: isRepeat)
      return nil
    }

    override func resignFirstResponder() -> Bool {
      guard super.resignFirstResponder() else { return false }
      stop(clearFocus: false)
      return true
    }

    @objc private func windowResigned(_ notification: Notification) { stop() }

    private func tearDownMonitors() {
      if let tap = cgTap {
        CGEvent.tapEnable(tap: tap, enable: false)
        if let source = cgRunLoopSource {
          CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        CFMachPortInvalidate(tap)
      }
      cgRunLoopSource = nil
      cgTap = nil
      if let monitor {
        NSEvent.removeMonitor(monitor)
      }
      monitor = nil
      NotificationCenter.default.removeObserver(
        self, name: NSWindow.didResignKeyNotification, object: nil)
    }

    func stop(clearFocus: Bool = true) {
      guard isRecording else { return }
      tearDownMonitors()
      cancelPendingTap()
      doubleTapCandidate = nil
      heldSided = []
      peakSided = []
      chordAborted = false
      issue = nil
      updateLabel()
      if clearFocus, let window, window.firstResponder === self {
        window.makeFirstResponder(nil)
      }
      config?.onRecording(false)
    }

    private func beginPendingTap(key: CGKeyCode, shortcut: Shortcut) {
      cancelPendingTap()
      let item = DispatchWorkItem { [weak self] in
        MainActor.assumeIsolated {
          guard let self, self.isRecording, self.pendingTap?.key == key else { return }
          self.pendingTap = nil
          self.commit(shortcut)
        }
      }
      pendingTap = PendingTap(key: key, shortcut: shortcut, timer: item)
      updateLabel()
      DispatchQueue.main.asyncAfter(deadline: .now() + Self.doubleTapWindow, execute: item)
    }

    private func cancelPendingTap() {
      pendingTap?.timer.cancel()
      pendingTap = nil
    }

    private func rawEventFlags(from event: NSEvent) -> UInt64 {
      if let cg = event.cgEvent {
        return cg.flags.rawValue
      }
      return UInt64(event.modifierFlags.rawValue)
    }

    private func record(_ event: NSEvent) {
      recordRaw(
        isKeyDown: event.type == .keyDown,
        keyCode: event.keyCode,
        rawFlags: rawEventFlags(from: event),
        isRepeat: event.type == .keyDown ? event.isARepeat : false)
    }

    private func recordRaw(
      isKeyDown: Bool, keyCode key: CGKeyCode, rawFlags: UInt64, isRepeat: Bool
    ) {
      issue = nil

      if isKeyDown {
        guard !isRepeat else { return }

        // Combine physically tracked left/right modifiers with any modifiers already held before click.
        var activeSided = heldSided
        let eventSided = SidedModifiers.fromRawEventFlags(rawFlags)
        // Reconcile any modifier family present on the keyDown event that wasn't tracked yet.
        let families: [(SidedModifiers, SidedModifiers)] = [
          (.leftControl, .rightControl),
          (.leftOption, .rightOption),
          (.leftShift, .rightShift),
          (.leftCommand, .rightCommand),
        ]
        for (left, right) in families {
          let pair: SidedModifiers = [left, right]
          if activeSided.intersection(pair).isEmpty {
            activeSided.formUnion(eventSided.intersection(pair))
          }
        }
        // macOS automatically sets `.maskSecondaryFn` on F1–F20 and arrow/navigation keys;
        // strip implicit Fn there so pressing Fn+F5 on a MacBook records clean `F5`.
        if Shortcut.implicitFnKeyCodes.contains(key) {
          activeSided.remove(.fn)
        } else if eventSided.contains(.fn) {
          activeSided.insert(.fn)
        }

        // Bare Esc cancels recording; Esc with modifiers (e.g. ⌘Esc / ⌥Esc) is recordable.
        if key == 53 && activeSided.isEmpty {
          stop()
          return
        }

        doubleTapCandidate = nil
        chordAborted = !heldSided.isEmpty
        peakSided = []

        if activeSided.isEmpty && Shortcut.functionKeyCodes.contains(key) {
          if let pending = pendingTap, pending.key == key {
            cancelPendingTap()
            commit(Shortcut.doubleTap(key))
          } else {
            beginPendingTap(key: key, shortcut: Shortcut(key))
          }
          return
        }

        cancelPendingTap()
        if activeSided.isEmpty {
          commit(Shortcut(key))
        } else {
          commit(Shortcut(key, sided: activeSided))
        }
      } else if let spec = SidedModifiers.spec(forKeyCode: key) {
        let isDown: Bool
        if spec.bit == .fn {
          isDown = CGEventFlags(rawValue: rawFlags).contains(.maskSecondaryFn)
        } else if spec.deviceBit != 0 && (rawFlags & 0x207f) != 0 {
          isDown = (rawFlags & spec.deviceBit) != 0
        } else {
          isDown = CGEventFlags(rawValue: rawFlags).contains(spec.flag) && !heldSided.contains(spec.bit)
        }

        if isDown {
          if heldSided.isEmpty {
            if let pending = pendingTap, pending.key == key {
              cancelPendingTap()
              doubleTapCandidate = key
            } else {
              cancelPendingTap()
              doubleTapCandidate = nil
            }
          } else {
            cancelPendingTap()
            doubleTapCandidate = nil
          }
          heldSided.insert(spec.bit)
          if !chordAborted {
            peakSided.insert(spec.bit)
          }
          if peakSided.count > 1 {
            doubleTapCandidate = nil
          }
          updateLabel()
        } else {
          heldSided.remove(spec.bit)
          if heldSided.isEmpty {
            let captured = peakSided
            let aborted = chordAborted
            let candidate = doubleTapCandidate
            peakSided = []
            chordAborted = false
            doubleTapCandidate = nil
            guard !aborted, !captured.isEmpty else {
              updateLabel()
              return
            }
            if captured.count == 1, let single = captured.activeSpecs.first {
              if candidate == single.keyCode {
                commit(Shortcut.doubleTap(single.keyCode))
              } else {
                beginPendingTap(key: single.keyCode, shortcut: Shortcut(single.keyCode))
              }
            } else {
              commit(Shortcut.modifierChord(sided: captured))
            }
          } else {
            updateLabel()
          }
        }
      }
    }

    private func commit(_ shortcut: Shortcut) {
      if !shortcut.valid {
        issue = .missingModifier
      } else if config?.onChange(shortcut) == true {
        stop()
        return
      } else {
        issue = .conflict
      }
      updateLabel()
    }
  }
}
