import AppKit
@preconcurrency import ApplicationServices
import Carbon.HIToolbox
import OSLog
import RemoteCore

let mic3Log = Logger(subsystem: "io.github.dji-vibe-mic.mic3", category: "Mic3Button")

extension Shortcut {
  private static func sidedCap(_ spec: SidedModifiers.Spec, in language: AppLanguage) -> String {
    if spec.bit == .fn { return "fn" }
    let side = spec.isRight ? language.text("右", "R") : language.text("左", "L")
    let symbol: String
    switch spec.keyCode {
    case 54, 55: symbol = "⌘"
    case 56, 60: symbol = "⇧"
    case 58, 61: symbol = "⌥"
    default: symbol = "⌃"
    }
    return side + symbol
  }

  func keycaps(in language: AppLanguage) -> [String] {
    if standalone != nil {
      let cap: String
      if key == 63 {
        cap = "fn"
      } else if let spec = SidedModifiers.spec(forKeyCode: key) {
        cap = Self.sidedCap(spec, in: language)
      } else {
        cap = translatedKey(in: language)
      }
      return isDoubleTap ? [cap, cap] : [cap]
    }
    var caps: [String] = []
    if hasExplicitSides {
      for spec in effectiveSidedModifiers.activeSpecs {
        caps.append(Self.sidedCap(spec, in: language))
      }
    } else {
      if flags.contains(.maskControl) { caps.append("⌃") }
      if flags.contains(.maskAlternate) { caps.append("⌥") }
      if flags.contains(.maskShift) { caps.append("⇧") }
      if flags.contains(.maskCommand) { caps.append("⌘") }
      if flags.contains(.maskSecondaryFn) { caps.append("fn") }
    }
    if isModifierChord { return caps }
    let symbols: [UInt16: String] = [
      36: "↩", 48: "⇥", 49: language.text("空格", "Space"), 51: "⌫", 53: "Esc",
      64: "F17", 65: "Num.", 67: "Num*", 69: "Num+", 71: language.text("清除", "Clear"),
      75: "Num/", 76: "⌤", 78: "Num-", 79: "F18", 80: "F19", 81: "Num=",
      82: "Num0", 83: "Num1", 84: "Num2", 85: "Num3", 86: "Num4",
      87: "Num5", 88: "Num6", 89: "Num7", 90: "F20", 91: "Num8", 92: "Num9",
      96: "F5", 97: "F6", 98: "F7", 99: "F3", 100: "F8", 101: "F9", 103: "F11", 105: "F13",
      106: "F16", 107: "F14", 109: "F10", 111: "F12", 113: "F15",
      114: language.text("帮助", "Help"), 115: "↖", 116: "⇞", 117: "⌦",
      118: "F4", 119: "↘", 120: "F2", 121: "⇟", 122: "F1",
      123: "←", 124: "→", 125: "↓", 126: "↑",
    ]
    let mainCap = symbols[key] ?? translatedKey(in: language)
    if isDoubleTap && caps.isEmpty {
      return [mainCap, mainCap]
    }
    return caps + [mainCap]
  }

  /// VoiceOver should pronounce a shortcut even when its punctuation
  /// setting skips the modifier glyphs or the Return arrow.
  func spoken(in language: AppLanguage) -> String {
    let names: [Character: String] = [
      "⌃": "Control", "⌥": "Option", "⇧": "Shift", "⌘": "Command",
      "↩": language.text("回车", "Return"), "⌤": language.text("数字键盘回车", "Enter"),
      "⇥": language.text("制表", "Tab"), "⌫": language.text("删除", "Delete"),
      "⌦": language.text("向前删除", "Forward Delete"), "↖": "Home", "↘": "End",
      "⇞": language.text("上一页", "Page Up"), "⇟": language.text("下一页", "Page Down"),
      "←": language.text("向左", "Left Arrow"), "→": language.text("向右", "Right Arrow"),
      "↓": language.text("向下", "Down Arrow"), "↑": language.text("向上", "Up Arrow"),
    ]
    let caps = keycaps(in: language)
    if isDoubleTap, let first = caps.first {
      let base = first.map { names[$0] ?? String($0) }.joined()
      return language.text("双击\(base)", "Double-tap \(base)")
    }
    return caps.map { cap in
      cap.map { names[$0] ?? String($0) }.joined()
    }.joined(separator: language.text("，", ", "))
  }

  private func translatedKey(in language: AppLanguage) -> String {
    let fallback = language.text("键 \(key)", "Key \(key)")
    guard let input = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
      let raw = TISGetInputSourceProperty(input, kTISPropertyUnicodeKeyLayoutData)
    else { return fallback }
    let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue()
    guard let bytes = CFDataGetBytePtr(data) else { return fallback }
    let layout = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
    var state: UInt32 = 0
    var length = 0
    var result = [UniChar](repeating: 0, count: 8)
    let status = UCKeyTranslate(
      layout, key, UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
      OptionBits(kUCKeyTranslateNoDeadKeysMask), &state, result.count, &length, &result)
    guard status == noErr, length > 0 else { return fallback }
    let label = String(utf16CodeUnits: result, count: length).uppercased()
    guard label.rangeOfCharacter(from: .controlCharacters) == nil else { return fallback }
    return label
  }
}

/// This only holds object identities for one gesture. No value, selected text,
/// screen contents or clipboard is requested from any application.
struct Focus {
  let pid: pid_t
  private let window: AXUIElement?
  private let element: AXUIElement?

  // Counts and elapsed time only. No key codes or mouse coordinates.
  // This also catches edits inside one shared accessibility element.
  private let inputStamp: [UInt32]
  private let globalTrigger: Bool
  private static let interactions: [CGEventType] = [
    .leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown, .keyUp, .flagsChanged, .scrollWheel,
  ]
  private static func activity() -> [UInt32] {
    interactions.map {
      CGEventSource.counterForEventType(.combinedSessionState, eventType: $0)
    }
  }

  // A button report may have been waiting behind a user interaction on
  // the main queue. Reject it even if both focus snapshots would match.
  static func quiet(since arrival: Int, now: Int, age: (CGEventType) -> TimeInterval) -> Bool {
    guard arrival >= 0, arrival <= now + 1, now - arrival < 170 else { return false }
    let elapsed = Double(max(0, now - arrival) + 1) / 1000
    return interactions.allSatisfy { age($0) > elapsed }
  }

  static var allowed: Bool {
    #if DVM_SDK_27_3 || (SWIFT_PACKAGE && compiler(>=6.4.4))
      if #available(macOS 27.3, *) {
        let scope = kAXTrustedCheckOptionTargetBundleIdentifier as String
        return AXIsProcessTrustedWithOptions(
          [scope: kAXTrustedCheckTargetAllApplications] as CFDictionary)
          || CGPreflightPostEventAccess()
      }
    #endif
    return AXIsProcessTrusted() || CGPreflightPostEventAccess()
  }

  static func request() {
    let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
    var options: [String: Any] = [prompt: true]
    #if DVM_SDK_27_3 || (SWIFT_PACKAGE && compiler(>=6.4.4))
      if #available(macOS 27.3, *) {
        options[kAXTrustedCheckOptionTargetBundleIdentifier as String] =
          kAXTrustedCheckTargetAllApplications
      }
    #endif
    _ = AXIsProcessTrustedWithOptions(options as CFDictionary)
  }

  // Dictation clients may leave a non-Fn modifier latched after pasting.
  // Only a standalone Fn can use an isolated event source in that case.
  static func modifiersPermit(
    _ flags: CGEventFlags, standaloneFn: Bool,
    hardware: CGEventFlags = [],
    age: (CGEventType) -> TimeInterval
  ) -> Bool {
    // NX_DEVICE L/R Control, Shift, Command, Option bits from IOLLEvent.h.
    // A real held modifier can stay quiet indefinitely. Do not bypass
    // side-specific keyboard flags, an Fn hold, or a new HID transition.
    if !standaloneFn { return flags.intersection(Shortcut.mask.union(.maskSecondaryFn)).isEmpty }
    let all = flags.union(hardware)
    guard !all.contains(.maskSecondaryFn), all.rawValue & 0x207f == 0 else { return false }
    if all.intersection(Shortcut.mask).isEmpty { return true }
    guard !flags.intersection(Shortcut.mask).isEmpty else { return false }
    return [CGEventType.keyDown, .keyUp, .flagsChanged].allSatisfy { age($0) > 0.25 }
  }

  static func residualCommand(
    _ combined: CGEventFlags, _ hardware: CGEventFlags,
    forReturn: Bool, commandDown: Bool, quietFor: Double
  ) -> Bool {
    let all = combined.union(hardware)
    let keys = Shortcut.mask.union(.maskSecondaryFn)
    return forReturn && !commandDown && quietFor >= 0.25
      && combined.intersection(keys) == .maskCommand
      && all.intersection(keys) == .maskCommand && all.rawValue & 0x207f == 0
  }

  static func supportsReturn(role: String?, subrole: String?, subroleStatus: AXError) -> Bool {
    guard role == kAXTextAreaRole || role == kAXTextFieldRole || role == kAXComboBoxRole else {
      return false
    }
    switch subroleStatus {
    case .success:
      guard let subrole else { return false }
      return subrole != kAXSecureTextFieldSubrole
    case .attributeUnsupported, .noValue:
      return true
    default:
      return false
    }
  }

  static func current(
    since arrival: Int? = nil, forFn: Bool = false, forModifierChord: Bool = false,
    forGlobalKey: Bool = false, forReturn: Bool = false
  )
    -> Focus?
  {
    let started = uptimeMS()
    let isGlobal = forFn || forModifierChord || forGlobalKey
    let app = NSWorkspace.shared.frontmostApplication
    let allowedFrontmost = app.map { !$0.isTerminated && (isGlobal || $0.processIdentifier != getpid()) } ?? false
    guard allowed, !IsSecureEventInputEnabled(), let app, allowedFrontmost
    else {
      if isGlobal {
        let selfFocused = NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid()
        mic3Log.notice(
          "Global shortcut blocked: allowed=\(allowed,privacy:.public) secure=\(IsSecureEventInputEnabled(),privacy:.public) selfFocused=\(selfFocused,privacy:.public)"
        )
      }
      return nil
    }
    let combined = CGEventSource.flagsState(.combinedSessionState)
    let hardware = CGEventSource.flagsState(.hidSystemState)
    let ordinary = modifiersPermit(
      combined, standaloneFn: isGlobal && CGPreflightPostEventAccess(),
      hardware: hardware,
      age: { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) })
    // Dictation may also leave CGEventSource.keyState(.hidSystemState, 55) set.
    // Only the sided NX_DEVICE bits distinguished that state from the keyboard.
    let held = forReturn && combined.union(hardware).rawValue & 0x207f != 0
    let special =
      !ordinary
      && residualCommand(
        combined, hardware, forReturn: forReturn,
        commandDown: held,
        quietFor: [CGEventType.flagsChanged, .keyDown, .keyUp].map {
          CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0)
        }.min() ?? 0)
    guard !held, ordinary || special else {
      mic3Log.notice("Blocked modifier, command held: \(held,privacy:.public)")
      return nil
    }
    let stamp = activity()
    if let arrival,
      !quiet(
        since: arrival, now: uptimeMS(),
        age: {
          CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0)
        })
    {
      if isGlobal { mic3Log.notice("Global shortcut blocked: concurrent input") }
      return nil
    }
    // A global Fn or modifier-chord tap has no text target. Only skip querying
    // the editor when macOS specifically authorizes event posting. Keep all other
    // shortcuts on the original window + focused-element checks.
    if isGlobal && CGPreflightPostEventAccess() {
      return Focus(
        pid: app.processIdentifier, window: nil, element: nil, inputStamp: stamp,
        globalTrigger: true)
    }
    let target = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetMessagingTimeout(target, forReturn ? 0.2 : 0.08)
    func query(_ name: String) -> (AXUIElement?, AXError) {
      var ref: CFTypeRef?
      let code = AXUIElementCopyAttributeValue(target, name as CFString, &ref)
      guard code == .success, let ref, CFGetTypeID(ref) == AXUIElementGetTypeID() else {
        return (nil, code)
      }
      return ((ref as! AXUIElement), code)
    }
    let (window, winCode) = query(kAXFocusedWindowAttribute)
    let (element, elemCode) = query(kAXFocusedUIElementAttribute)
    let apiDisabled = winCode == .apiDisabled || elemCode == .apiDisabled
    let elapsed = uptimeMS() - started
    let withinBudget = elapsed < (forReturn ? 300 : 150)
    let sameFrontmost =
      NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier
    guard !apiDisabled, stamp == activity(), withinBudget, sameFrontmost,
      !special || (window != nil && element != nil)
    else {
      mic3Log.notice(
        "No stable input focus: app=\(app.bundleIdentifier ?? "?",privacy:.public) win=\(winCode.rawValue,privacy:.public) elem=\(elemCode.rawValue,privacy:.public) elapsed=\(elapsed,privacy:.public)ms special=\(special,privacy:.public)"
      )
      return nil
    }
    if special, let element {
      var role: CFTypeRef?
      var subrole: CFTypeRef?
      let rc = AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role)
      let subrc = AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subrole)
      guard rc == .success,
        supportsReturn(role: role as? String, subrole: subrole as? String, subroleStatus: subrc),
        !IsSecureEventInputEnabled(), activity() == stamp, uptimeMS() - started < 300,
        NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier
      else {
        mic3Log.notice("Residual command outside verified text field")
        return nil
      }
      mic3Log.notice("Text input: isolated Return")
    }
    return Focus(
      pid: app.processIdentifier, window: window, element: element, inputStamp: stamp,
      globalTrigger: false)
  }

  /// Construct the entire chord before posting anything, including exact left/right hardware side bits.
  static func events(for shortcut: Shortcut, isolate: Bool = false) -> [CGEvent] {
    let usesModifierPulse = shortcut.standalone != nil || shortcut.isModifierChord
    let state: CGEventSourceStateID =
      usesModifierPulse && !isolate
      ? .combinedSessionState : .privateState
    guard let source = CGEventSource(stateID: state) else { return [] }
    var sequence: [CGEvent] = []
    for step in shortcut.strokes {
      guard
        let event = CGEvent(
          keyboardEventSource: source, virtualKey: step.key,
          keyDown: step.pressed)
      else { return [] }
      if step.modifier { event.type = .flagsChanged }
      let needsSideBits = shortcut.hasExplicitSides || shortcut.isModifierChord || shortcut.standalone != nil
      if needsSideBits && !step.flags.isEmpty && step.deviceBits != 0 {
        event.flags = CGEventFlags(rawValue: step.flags.rawValue | step.deviceBits)
      } else {
        event.flags = step.flags
      }
      sequence.append(event)
    }
    return sequence
  }

  // Enqueue the release independently of gesture cancellation. The next
  // gesture cannot start a new send during the pulse.
  static func post(
    _ sequence: [CGEvent], for shortcut: Shortcut,
    emit: @escaping (CGEvent) -> Void,
    later: (Int, @escaping @MainActor () -> Void) -> Void
  ) {
    if shortcut.isDoubleTap, sequence.count == 4 {
      let holdMS = shortcut.key == 63 ? 30 : 28
      let gapMS = 72
      let secondDownMS = holdMS + gapMS
      let secondUpMS = secondDownMS + holdMS
      emit(sequence[0])
      later(holdMS) { emit(sequence[1]) }
      later(secondDownMS) { emit(sequence[2]) }
      later(secondUpMS) { emit(sequence[3]) }
      return
    }
    let usesModifierPulse = shortcut.standalone != nil || shortcut.isModifierChord
    guard usesModifierPulse,
      sequence.count >= 2, sequence.count.isMultiple(of: 2)
    else {
      sequence.forEach(emit)
      return
    }
    let split = sequence.count / 2
    let press = sequence[..<split]
    let release = sequence[split...]
    let holdMS = shortcut == Shortcut(63) ? 24 : 16
    press.forEach(emit)
    later(holdMS) { release.forEach(emit) }
  }

  func send(_ shortcut: Shortcut, isGlobalHotkey: Bool = false, recheck: Bool = true) -> Bool {
    let started = uptimeMS()
    let isModifiedSpace = shortcut.key == 49 && !shortcut.effectiveSidedModifiers.isEmpty
    let allowedGlobal =
      isGlobalHotkey || shortcut.standalone != nil || shortcut.isModifierChord
      || shortcut.isFunctionKey || shortcut.usesFn || isModifiedSpace
    guard !globalTrigger || allowedGlobal else {
      return false
    }
    if recheck {
      guard
        let end = Self.current(
          forFn: globalTrigger && shortcut.key == 63 && shortcut.standalone != nil,
          forModifierChord: globalTrigger && (shortcut.isModifierChord || shortcut.standalone != nil),
          forGlobalKey: globalTrigger && allowedGlobal,
          forReturn: shortcut == Shortcut(36)), pid == end.pid,
        window == end.window, element == end.element,
        inputStamp == end.inputStamp
      else { return false }
    }
    let isolate =
      globalTrigger && allowedGlobal
      && !CGEventSource.flagsState(.combinedSessionState).intersection(Shortcut.mask).isEmpty
    let sequence = Self.events(for: shortcut, isolate: isolate)
    if isolate { mic3Log.notice("Isolated global modifier pulse") }
    guard !sequence.isEmpty, Self.activity() == inputStamp,
      NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
      !IsSecureEventInputEnabled(), uptimeMS() - started < (shortcut == Shortcut(36) ? 300 : 150)
    else { return false }
    Self.post(sequence, for: shortcut, emit: { $0.post(tap: .cghidEventTap) }) { delay, release in
      DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delay)) {
        release()
        mic3Log.notice("Modifier pulse up posted")
      }
      mic3Log.notice("Modifier pulse down posted")
    }
    return true
  }
}
