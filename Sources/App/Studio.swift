import AppKit
import SwiftUI

enum Studio {
  static let size = CGSize(width: 900, height: 608)
  static let sidebarWidth: CGFloat = 212
  static let contentPadding: CGFloat = 28
  static let headerHeight: CGFloat = 56
  static let paneVerticalPadding: CGFloat = 20
  static let sectionGap: CGFloat = 20
  static let sectionHeaderGap: CGFloat = 8
  static let cardPadding: CGFloat = 16
  static let rowHeightSingle: CGFloat = 44
  static let rowHeightSubtitle: CGFloat = 56

  /// Concentric border-radius tokens on a strict 4pt grid (R_outer = R_inner + padding).
  enum Radius {
    static let window: CGFloat = 20
    static let card: CGFloat = 12
    static let footer: CGFloat = 12
    static let menu: CGFloat = 12
    static let nav: CGFloat = 8
    static let tile: CGFloat = 8
    static let control: CGFloat = 8
    static let icon: CGFloat = 4
    static let segThumb: CGFloat = 4
    static let battery: CGFloat = 4
  }

  // Cool-tinted macOS dark-mode semantic tokens (quiet solid borders, desaturated accents)
  static let sidebar = Color(red: 0.129, green: 0.133, blue: 0.153)
  static let sidebarRule = Color(red: 0.180, green: 0.188, blue: 0.216)
  static let panel = Color(red: 0.102, green: 0.106, blue: 0.122)
  static let ink = Color(red: 0.075, green: 0.078, blue: 0.094)
  static let groupFill = Color(red: 0.141, green: 0.145, blue: 0.169)
  static let groupBorder = Color(red: 0.192, green: 0.200, blue: 0.231)
  static let inset = Color(red: 0.110, green: 0.114, blue: 0.133)
  static let insetBorder = Color(red: 0.180, green: 0.188, blue: 0.220)
  static let rule = Color(red: 0.184, green: 0.192, blue: 0.224)

  static let accent = Color(red: 0.180, green: 0.525, blue: 0.961)
  static let blue = Color(red: 0.361, green: 0.643, blue: 1.000)
  static let accentSoft = Color(red: 0.106, green: 0.169, blue: 0.251)
  static let accentBorder = Color(red: 0.169, green: 0.290, blue: 0.451)

  static let white = Color(red: 0.949, green: 0.953, blue: 0.961)
  static let secondary = Color(red: 0.596, green: 0.612, blue: 0.651)
  static let silver = secondary
  static let tertiary = Color(red: 0.416, green: 0.431, blue: 0.478)
  static let disabled = Color(red: 0.357, green: 0.373, blue: 0.420)

  static let green = Color(red: 0.220, green: 0.788, blue: 0.420)
  static let greenSoft = Color(red: 0.094, green: 0.176, blue: 0.129)
  static let greenBorder = Color(red: 0.149, green: 0.310, blue: 0.212)

  static let amber = Color(red: 0.941, green: 0.643, blue: 0.294)
  static let amberSoft = Color(red: 0.180, green: 0.137, blue: 0.086)
  static let amberBorder = Color(red: 0.329, green: 0.239, blue: 0.125)
  static let amberText = Color(red: 0.957, green: 0.761, blue: 0.502)

  static let red = Color(red: 0.925, green: 0.333, blue: 0.322)
  static let redSoft = Color(red: 0.192, green: 0.106, blue: 0.110)
  static let redBorder = Color(red: 0.345, green: 0.169, blue: 0.176)

  static let violet = Color(red: 0.647, green: 0.545, blue: 1.000)
  static let violetSoft = Color(red: 0.137, green: 0.114, blue: 0.220)
  static let violetBorder = Color(red: 0.255, green: 0.208, blue: 0.420)

  static let indigo = Color(red: 0.400, green: 0.396, blue: 0.886)
  static let slate = Color(red: 0.373, green: 0.388, blue: 0.431)
  static let ctrlFill = Color(red: 0.200, green: 0.208, blue: 0.239)
  static let ctrlBorder = Color(red: 0.267, green: 0.278, blue: 0.322)
}

enum StatusTone {
  case green, amber, blue, violet, red, muted

  var background: Color {
    switch self {
    case .green: Studio.greenSoft
    case .amber: Studio.amberSoft
    case .blue: Studio.accentSoft
    case .violet: Studio.violetSoft
    case .red: Studio.redSoft
    case .muted: Color(red: 0.169, green: 0.173, blue: 0.200)
    }
  }

  var border: Color {
    switch self {
    case .green: Studio.greenBorder
    case .amber: Studio.amberBorder
    case .blue: Studio.accentBorder
    case .violet: Studio.violetBorder
    case .red: Studio.redBorder
    case .muted: Color(red: 0.231, green: 0.239, blue: 0.275)
    }
  }

  var foreground: Color {
    switch self {
    case .green: Studio.green
    case .amber: Studio.amber
    case .blue: Studio.blue
    case .violet: Studio.violet
    case .red: Studio.red
    case .muted: Studio.secondary
    }
  }
}

/// Subtle tactile press feedback (`scale(0.97)`, `120ms ease-out`) per emil-design-engineering.
struct PressScaleButtonStyle: ButtonStyle {
  @Environment(\.accessibilityReduceMotion) private var reduced
  @Environment(\.isEnabled) private var enabled

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .scaleEffect(configuration.isPressed && !reduced ? 0.97 : 1.0)
      .opacity(!enabled ? 0.45 : configuration.isPressed ? 0.84 : 1.0)
      .animation(reduced ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
  }
}

/// Native-feeling macOS bezel button obeying the 6pt concentric control radius.
struct VibeButtonStyle: ButtonStyle {
  var prominent = false
  var height: CGFloat = 28
  var fillWidth = false
  @Environment(\.accessibilityReduceMotion) private var reduced
  @Environment(\.isEnabled) private var enabled

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.system(size: height >= 30 ? 13 : 12, weight: .medium))
      .foregroundStyle(Studio.white)
      .padding(.horizontal, 12)
      .frame(maxWidth: fillWidth ? .infinity : nil)
      .frame(height: height)
      .background(
        prominent ? Studio.accent : Studio.ctrlFill,
        in: RoundedRectangle(cornerRadius: Studio.Radius.control, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: Studio.Radius.control, style: .continuous)
          .strokeBorder(
            prominent ? Color(red: 0.282, green: 0.600, blue: 0.980) : Studio.ctrlBorder,
            lineWidth: 1))
      .contentShape(RoundedRectangle(cornerRadius: Studio.Radius.control, style: .continuous))
      .scaleEffect(configuration.isPressed && !reduced ? 0.97 : 1.0)
      .opacity(!enabled ? 0.45 : configuration.isPressed ? 0.85 : 1.0)
      .animation(reduced ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
  }
}

/// Native AppKit single-line API key input that avoids SwiftUI `SecureField`'s macOS ScrollView
/// floating field-editor bug and `NSSecureTextField`'s disabled `⌘X`/`⌘C` beep:
/// - Automatically masks into bullets when unfocused for privacy.
/// - Switches cleanly to the real secret while editing (or when revealed) so `⌘V`/`⌘X`/`⌘C`/`⌘A`/`⌘Z`
///   all work natively without any system beep.
struct SecretKeyField: View {
  let placeholder: String
  @Binding var text: String
  var hasError: Bool = false
  let onSubmit: () -> Void

  @State private var revealed = false
  @State private var focused = false

  var body: some View {
    HStack(spacing: 4) {
      AppKitSecretTextField(
        placeholder: placeholder,
        text: $text,
        revealed: revealed,
        onFocusChange: { focused = $0 },
        onSubmit: onSubmit
      )
      .frame(maxWidth: .infinity)
      .frame(height: 16)

      if !text.isEmpty {
        Button {
          revealed.toggle()
        } label: {
          Image(systemName: revealed ? "eye.slash" : "eye")
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(Studio.tertiary)
            .frame(width: 20, height: 20)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
      }
    }
    .padding(.leading, 8)
    .padding(.trailing, 4)
    .frame(width: 256, height: 28)
    .background(
      Studio.inset,
      in: RoundedRectangle(cornerRadius: Studio.Radius.control, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: Studio.Radius.control, style: .continuous)
        .strokeBorder(
          hasError ? Studio.redBorder : (focused ? Studio.accentBorder : Studio.insetBorder),
          lineWidth: 1))
  }
}

private struct AppKitSecretTextField: NSViewRepresentable {
  let placeholder: String
  @Binding var text: String
  let revealed: Bool
  let onFocusChange: (Bool) -> Void
  let onSubmit: () -> Void

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  func makeNSView(context: Context) -> KeyEditingTextField {
    let field = KeyEditingTextField()
    field.delegate = context.coordinator
    field.isBordered = false
    field.isBezeled = false
    field.drawsBackground = false
    field.focusRingType = .none
    field.font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
    field.textColor = NSColor(srgbRed: 0.949, green: 0.953, blue: 0.961, alpha: 1)
    field.usesSingleLineMode = true
    field.maximumNumberOfLines = 1
    field.cell?.isScrollable = true
    field.cell?.wraps = false
    field.lineBreakMode = .byTruncatingTail
    field.wantsLayer = true
    field.clipsToBounds = true
    field.rawSecret = text
    field.revealed = revealed
    field.placeholderAttributedString = Self.attributedPlaceholder(placeholder)
    field.onBeginEditing = { [weak field] in
      context.coordinator.parent.onFocusChange(true)
      _ = field
    }
    field.syncDisplayedValue()
    return field
  }

  func updateNSView(_ field: KeyEditingTextField, context: Context) {
    context.coordinator.parent = self
    field.placeholderAttributedString = Self.attributedPlaceholder(placeholder)
    let revealedChanged = field.revealed != revealed
    field.revealed = revealed
    let textChangedExternally = context.coordinator.lastSyncedText != text
    context.coordinator.lastSyncedText = text
    if field.currentEditor() == nil {
      if field.rawSecret != text || revealedChanged {
        field.rawSecret = text
        field.syncDisplayedValue()
      }
    } else if textChangedExternally && text.isEmpty && !field.rawSecret.isEmpty {
      field.rawSecret = ""
      field.stringValue = ""
    }
  }

  private static func attributedPlaceholder(_ string: String) -> NSAttributedString {
    NSAttributedString(
      string: string,
      attributes: [
        .font: NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular),
        .foregroundColor: NSColor(srgbRed: 0.416, green: 0.431, blue: 0.478, alpha: 1),
      ])
  }

  final class Coordinator: NSObject, NSTextFieldDelegate {
    var parent: AppKitSecretTextField
    var lastSyncedText: String
    init(_ parent: AppKitSecretTextField) {
      self.parent = parent
      self.lastSyncedText = parent.text
    }

    func controlTextDidBeginEditing(_ obj: Notification) {
      parent.onFocusChange(true)
    }

    func controlTextDidChange(_ obj: Notification) {
      guard let field = obj.object as? KeyEditingTextField else { return }
      field.rawSecret = field.stringValue
      lastSyncedText = field.rawSecret
      if parent.text != field.rawSecret {
        parent.text = field.rawSecret
      }
    }

    func controlTextDidEndEditing(_ obj: Notification) {
      parent.onFocusChange(false)
      if let field = obj.object as? KeyEditingTextField {
        field.rawSecret = parent.text
        field.syncDisplayedValue()
      }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector)
      -> Bool
    {
      if commandSelector == #selector(NSResponder.insertNewline(_:)) {
        control.window?.makeFirstResponder(nil)
        parent.onSubmit()
        return true
      }
      return false
    }
  }
}

private final class KeyEditingTextField: NSTextField {
  var rawSecret: String = ""
  var revealed: Bool = false
  var onBeginEditing: (() -> Void)?

  override func becomeFirstResponder() -> Bool {
    // Load the real secret before AppKit creates the field editor so typing/cut/copy/paste
    // operates on the actual API key rather than placeholder dots.
    stringValue = rawSecret
    let ok = super.becomeFirstResponder()
    if ok {
      onBeginEditing?()
      if let editor = currentEditor() as? NSTextView {
        editor.insertionPointColor = NSColor(srgbRed: 0.361, green: 0.643, blue: 1.0, alpha: 1)
      }
    }
    return ok
  }

  func syncDisplayedValue() {
    guard currentEditor() == nil else { return }
    if rawSecret.isEmpty {
      stringValue = ""
    } else if revealed {
      stringValue = rawSecret
    } else {
      stringValue = String(repeating: "•", count: min(22, max(8, rawSecret.count)))
    }
  }

  override func layout() {
    super.layout()
    // Keep any attached field editor clip view strictly pinned inside this control's bounds.
    for sub in subviews where sub.frame != bounds {
      sub.frame = bounds
    }
  }
}

/// Native macOS dropdown button whose bezel width hugs the currently selected item's label
/// (instead of expanding to the longest hidden option in the menu).
struct FitMenuPicker<Option: Identifiable & Hashable>: View {
  let options: [Option]
  let selection: Option
  let title: (Option) -> String
  let onSelect: (Option) -> Void

  var body: some View {
    Menu {
      ForEach(options) { option in
        Button {
          onSelect(option)
        } label: {
          HStack {
            Text(title(option))
            if option == selection {
              Image(systemName: "checkmark")
            }
          }
        }
      }
    } label: {
      Text(title(selection))
        .font(.system(size: 12.5, weight: .regular))
        .foregroundStyle(Studio.white)
        .lineLimit(1)
    }
    .menuStyle(.borderlessButton)
    .fixedSize()
    .padding(.leading, 12)
    .padding(.trailing, 8)
    .frame(height: 28)
    .background(
      Studio.ctrlFill,
      in: RoundedRectangle(cornerRadius: Studio.Radius.control, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: Studio.Radius.control, style: .continuous)
        .strokeBorder(Studio.ctrlBorder, lineWidth: 1))
  }
}

/// Compact API-key confirm button supporting neutral, verified (green), and error (red) states.
struct KeyActionButtonStyle: ButtonStyle {
  enum Tone { case neutral, green, red }
  var tone: Tone = .neutral
  @Environment(\.accessibilityReduceMotion) private var reduced
  @Environment(\.isEnabled) private var enabled

  private var fill: Color {
    switch tone {
    case .neutral: Studio.ctrlFill
    case .green: Studio.greenSoft
    case .red: Studio.redSoft
    }
  }

  private var border: Color {
    switch tone {
    case .neutral: Studio.ctrlBorder
    case .green: Studio.greenBorder
    case .red: Studio.redBorder
    }
  }

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.system(size: 12, weight: .medium))
      .foregroundStyle(Studio.white)
      .padding(.horizontal, 12)
      .frame(height: 28)
      .background(
        fill,
        in: RoundedRectangle(cornerRadius: Studio.Radius.control, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: Studio.Radius.control, style: .continuous)
          .strokeBorder(border, lineWidth: 1))
      .contentShape(RoundedRectangle(cornerRadius: Studio.Radius.control, style: .continuous))
      .scaleEffect(configuration.isPressed && !reduced ? 0.97 : 1.0)
      .opacity(!enabled ? 0.65 : configuration.isPressed ? 0.85 : 1.0)
      .animation(reduced ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
  }
}

struct StatusPill: View {
  let text: String
  let tone: StatusTone
  var filledDot = true

  var body: some View {
    HStack(spacing: 4) {
      if filledDot {
        Circle()
          .fill(tone.foreground)
          .frame(width: 6, height: 6)
      } else {
        Circle()
          .stroke(tone.foreground, lineWidth: 1.3)
          .frame(width: 6, height: 6)
      }
      Text(text)
        .font(.system(size: 11.5, weight: .medium))
        .foregroundStyle(tone.foreground)
        .lineLimit(1)
    }
    .fixedSize(horizontal: true, vertical: false)
    .padding(.horizontal, 8)
    .frame(height: 24)
    .background(tone.background, in: Capsule())
    .overlay(Capsule().strokeBorder(tone.border, lineWidth: 1))
  }
}

struct CapsuleBadge: View {
  let text: String
  let tone: StatusTone

  var body: some View {
    Text(text)
      .font(.system(size: 11, weight: .medium))
      .foregroundStyle(tone.foreground)
      .lineLimit(1)
      .fixedSize(horizontal: true, vertical: false)
      .padding(.horizontal, 12)
      .frame(height: 24)
      .background(tone.background, in: Capsule())
      .overlay(Capsule().strokeBorder(tone.border, lineWidth: 1))
  }
}

/// Six calibrated dark-mode speaker accent palettes (quiet, desaturated, high legibility).
struct SpeakerPalette {
  let foreground: Color
  let background: Color
  let border: Color

  static let all: [SpeakerPalette] = [
    // 1: Cool Sky Blue
    SpeakerPalette(
      foreground: Color(red: 0.361, green: 0.643, blue: 1.000),
      background: Color(red: 0.098, green: 0.161, blue: 0.247),
      border: Color(red: 0.169, green: 0.290, blue: 0.451)),
    // 2: Emerald Mint
    SpeakerPalette(
      foreground: Color(red: 0.227, green: 0.816, blue: 0.439),
      background: Color(red: 0.086, green: 0.176, blue: 0.125),
      border: Color(red: 0.145, green: 0.322, blue: 0.220)),
    // 3: Warm Amber
    SpeakerPalette(
      foreground: Color(red: 0.941, green: 0.643, blue: 0.294),
      background: Color(red: 0.180, green: 0.137, blue: 0.086),
      border: Color(red: 0.329, green: 0.239, blue: 0.125)),
    // 4: Soft Violet
    SpeakerPalette(
      foreground: Color(red: 0.647, green: 0.545, blue: 1.000),
      background: Color(red: 0.137, green: 0.114, blue: 0.220),
      border: Color(red: 0.255, green: 0.208, blue: 0.420)),
    // 5: Coral Rose
    SpeakerPalette(
      foreground: Color(red: 0.941, green: 0.459, blue: 0.541),
      background: Color(red: 0.180, green: 0.102, blue: 0.125),
      border: Color(red: 0.329, green: 0.173, blue: 0.216)),
    // 6: Cyan Teal
    SpeakerPalette(
      foreground: Color(red: 0.271, green: 0.780, blue: 0.855),
      background: Color(red: 0.086, green: 0.169, blue: 0.188),
      border: Color(red: 0.141, green: 0.310, blue: 0.349)),
  ]

  static func forIndex(_ index: Int) -> SpeakerPalette {
    all[abs(index) % all.count]
  }
}

/// Native AppKit single-line text input with full CJK IME composition support (never disrupts
/// marked Pinyin/Japanese/Korean text during SwiftUI re-renders) and full ⌘V/⌘C/⌘X/⌘A/Return.
struct SingleLineTextField: View {
  let placeholder: String
  @Binding var text: String
  var width: CGFloat? = nil
  var autoFocus = false
  let onSubmit: () -> Void

  @State private var focused = false

  var body: some View {
    AppKitPlainTextField(
      placeholder: placeholder,
      text: $text,
      autoFocus: autoFocus,
      onFocusChange: { focused = $0 },
      onSubmit: onSubmit
    )
    .frame(maxWidth: .infinity)
    .frame(height: 20)
    .padding(.horizontal, 8)
    .frame(width: width, height: 28)
    .background(
      Studio.inset,
      in: RoundedRectangle(cornerRadius: Studio.Radius.control, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: Studio.Radius.control, style: .continuous)
        .strokeBorder(focused ? Studio.accentBorder : Studio.insetBorder, lineWidth: 1))
  }
}

private struct AppKitPlainTextField: NSViewRepresentable {
  let placeholder: String
  @Binding var text: String
  let autoFocus: Bool
  let onFocusChange: (Bool) -> Void
  let onSubmit: () -> Void

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  func makeNSView(context: Context) -> IMEFriendlyTextField {
    let field = IMEFriendlyTextField()
    field.delegate = context.coordinator
    field.isBordered = false
    field.isBezeled = false
    field.drawsBackground = false
    field.focusRingType = .none
    field.font = NSFont.systemFont(ofSize: 12.5, weight: .regular)
    field.textColor = NSColor(srgbRed: 0.949, green: 0.953, blue: 0.961, alpha: 1)
    field.usesSingleLineMode = true
    field.maximumNumberOfLines = 1
    field.cell?.isScrollable = true
    field.cell?.wraps = false
    field.lineBreakMode = .byTruncatingTail
    field.wantsLayer = true
    field.clipsToBounds = true
    field.stringValue = text
    field.autoFocusOnAttach = autoFocus
    field.placeholderAttributedString = NSAttributedString(
      string: placeholder,
      attributes: [
        .font: NSFont.systemFont(ofSize: 12, weight: .regular),
        .foregroundColor: NSColor(srgbRed: 0.416, green: 0.431, blue: 0.478, alpha: 1),
      ])
    return field
  }

  func updateNSView(_ field: IMEFriendlyTextField, context: Context) {
    context.coordinator.parent = self
    let textChangedExternally = context.coordinator.lastSyncedText != text
    context.coordinator.lastSyncedText = text

    // Never touch `stringValue` while CJK IME is actively composing marked text (e.g. Pinyin
    // candidates during live waveform re-renders), or when the user is actively typing and the
    // SwiftUI binding has not changed externally.
    if let editor = field.currentEditor() as? NSTextView {
      if editor.hasMarkedText() { return }
      if textChangedExternally && field.stringValue != text {
        field.stringValue = text
      }
    } else if field.stringValue != text {
      field.stringValue = text
    }
  }

  final class Coordinator: NSObject, NSTextFieldDelegate {
    var parent: AppKitPlainTextField
    var lastSyncedText: String

    init(_ parent: AppKitPlainTextField) {
      self.parent = parent
      self.lastSyncedText = parent.text
    }

    func controlTextDidBeginEditing(_ obj: Notification) {
      parent.onFocusChange(true)
    }

    func controlTextDidChange(_ obj: Notification) {
      guard let field = obj.object as? NSTextField else { return }
      // Defer SwiftUI binding writes while IME has unmarked/marked composition text so the Pinyin
      // candidate window is never interrupted by a parent view re-render.
      if let editor = field.currentEditor() as? NSTextView, editor.hasMarkedText() {
        return
      }
      let value = field.stringValue
      lastSyncedText = value
      if parent.text != value {
        parent.text = value
      }
    }

    func controlTextDidEndEditing(_ obj: Notification) {
      parent.onFocusChange(false)
      if let field = obj.object as? NSTextField {
        let value = field.stringValue
        lastSyncedText = value
        if parent.text != value {
          parent.text = value
        }
      }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector)
      -> Bool
    {
      if commandSelector == #selector(NSResponder.insertNewline(_:)) {
        // Let CJK IME handle Return while composing marked text (confirming Pinyin/English).
        if textView.hasMarkedText() { return false }
        let value = textView.string
        lastSyncedText = value
        if parent.text != value {
          parent.text = value
        }
        control.window?.makeFirstResponder(nil)
        parent.onSubmit()
        return true
      }
      return false
    }
  }
}

private final class IMEFriendlyTextField: NSTextField {
  var autoFocusOnAttach = false
  private var didAutoFocus = false

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if autoFocusOnAttach && !didAutoFocus, let window {
      didAutoFocus = true
      DispatchQueue.main.async { [weak self, weak window] in
        guard let self, let window, self.window === window else { return }
        window.makeFirstResponder(self)
      }
    }
  }

  override func becomeFirstResponder() -> Bool {
    let ok = super.becomeFirstResponder()
    if ok, let editor = currentEditor() as? NSTextView {
      editor.insertionPointColor = NSColor(srgbRed: 0.361, green: 0.643, blue: 1.0, alpha: 1)
    }
    return ok
  }

  override func layout() {
    super.layout()
    for sub in subviews where sub.frame != bounds {
      sub.frame = bounds
    }
  }
}

/// Overlapping circular speaker avatar tokens for compact collapsed timeline rows.
struct SpeakerAvatarStack: View {
  let speakers: [String]
  var profiles: [VoiceprintProfile] = []
  let language: AppLanguage

  var body: some View {
    let speakerCount = speakers.count
    let shown = min(3, max(0, speakerCount))
    if shown > 0 {
      HStack(spacing: -4) {
        ForEach(0..<shown, id: \.self) { idx in
          let raw = speakers[idx]
          let cIdx = SpeakerIdentity.colorIndex(for: raw, fallbackIndex: idx, profiles: profiles)
          let p = SpeakerPalette.forIndex(cIdx)
          Text(SpeakerIdentity.shortGlyph(rawSpeaker: raw, orderIndex: idx))
            .font(.system(size: 9.5, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(p.foreground)
            .frame(width: 18, height: 18)
            .background(p.background, in: Circle())
            .overlay(Circle().strokeBorder(p.border, lineWidth: 1))
            .overlay(Circle().stroke(Studio.groupFill, lineWidth: 1.4))
            .zIndex(Double(shown - idx))
        }
        if speakerCount > shown {
          Text("+\(speakerCount - shown)")
            .font(.system(size: 8.5, weight: .semibold, design: .rounded))
            .foregroundStyle(Studio.secondary)
            .frame(width: 18, height: 18)
            .background(Studio.ctrlFill, in: Circle())
            .overlay(Circle().strokeBorder(Studio.ctrlBorder, lineWidth: 1))
            .overlay(Circle().stroke(Studio.groupFill, lineWidth: 1.4))
        }
      }
      .help(language.text("\(speakerCount) 位说话人", "\(speakerCount) speakers"))
    }
  }
}

/// Refined tinted capsule identifying a speaker turn inside an expanded dialogue transcript.
struct SpeakerPill: View {
  var rawSpeaker: String? = nil
  let orderIndex: Int
  var source: RecordingSource = .live
  var profiles: [VoiceprintProfile] = []
  let language: AppLanguage
  var interactive = false

  @State private var hovered = false

  var body: some View {
    let cIdx = SpeakerIdentity.colorIndex(
      for: rawSpeaker, fallbackIndex: orderIndex, profiles: profiles)
    let p = SpeakerPalette.forIndex(cIdx)
    let label = SpeakerIdentity.displayLabel(
      rawSpeaker: rawSpeaker, orderIndex: orderIndex, source: source, language: language)
    HStack(spacing: 4) {
      Circle()
        .fill(p.foreground)
        .frame(width: 5.5, height: 5.5)
      Text(label)
        .font(.system(size: 10.5, weight: .semibold))
        .foregroundStyle(p.foreground)
        .lineLimit(1)
    }
    .fixedSize(horizontal: true, vertical: false)
    .padding(.horizontal, 8)
    .frame(height: 20)
    .background(p.background, in: Capsule())
    .overlay(
      Capsule().strokeBorder(
        interactive && hovered ? p.foreground.opacity(0.75) : p.border,
        lineWidth: 1))
    .onHover { inside in
      guard interactive else { return }
      hovered = inside
    }
  }
}

struct InlineTag: View {
  let text: String
  let tone: StatusTone

  var body: some View {
    Text(text)
      .font(.system(size: 10.5, weight: .medium))
      .foregroundStyle(tone.foreground)
      .lineLimit(1)
      .padding(.horizontal, 8)
      .frame(minWidth: 40)
      .frame(height: 20)
      .background(
        tone.background,
        in: RoundedRectangle(cornerRadius: Studio.Radius.icon, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: Studio.Radius.icon, style: .continuous)
          .strokeBorder(tone.border, lineWidth: 1))
  }
}

struct GroupedCard<Content: View>: View {
  @ViewBuilder let content: Content

  var body: some View {
    VStack(spacing: 0) {
      content
    }
    .background(
      Studio.groupFill,
      in: RoundedRectangle(cornerRadius: Studio.Radius.card, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: Studio.Radius.card, style: .continuous)
        .strokeBorder(Studio.groupBorder, lineWidth: 1))
  }
}

struct SectionHeading: View {
  let title: String
  var trailing: String? = nil
  var trailingIcon: TablerGlyph? = nil
  var monospacedTrailing = false

  var body: some View {
    HStack(alignment: .firstTextBaseline) {
      Text(title)
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(Studio.secondary)
      Spacer()
      if let trailing {
        HStack(spacing: 4) {
          if let trailingIcon {
            TablerIcon(glyph: trailingIcon, size: 11.5)
          }
          Text(verbatim: trailing)
            .font(
              monospacedTrailing
                ? .system(size: 11, design: .monospaced)
                : .system(size: 11))
            .monospacedDigit()
        }
        .foregroundStyle(Studio.tertiary)
      }
    }
    .padding(.horizontal, 4)
  }
}

struct PaneHeader<Trailing: View>: View {
  let title: String
  @ViewBuilder let trailing: Trailing

  init(_ title: String, @ViewBuilder trailing: () -> Trailing = { EmptyView() }) {
    self.title = title
    self.trailing = trailing()
  }

  var body: some View {
    HStack(spacing: 8) {
      Text(title)
        .font(.system(size: 18, weight: .semibold))
        .foregroundStyle(Studio.white)
      Spacer(minLength: 12)
      trailing
    }
    .padding(.horizontal, Studio.contentPadding)
    .frame(height: Studio.headerHeight)
    .overlay(alignment: .bottom) {
      Rectangle().fill(Studio.rule).frame(height: 1)
    }
  }
}

struct FormDivider: View {
  var inset: CGFloat = Studio.cardPadding

  var body: some View {
    Rectangle()
      .fill(Studio.rule)
      .frame(height: 1)
      .padding(.leading, inset)
  }
}

struct FormRow<Content: View>: View {
  let title: String
  var subtitle: String? = nil
  var height: CGFloat? = nil
  var showsDivider = false
  @ViewBuilder let trailing: Content

  private var resolvedHeight: CGFloat {
    if let height { return height }
    return subtitle == nil ? Studio.rowHeightSingle : Studio.rowHeightSubtitle
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 12) {
        VStack(alignment: .leading, spacing: 4) {
          Text(title)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(Studio.white)
            .lineLimit(1)
          if let subtitle {
            Text(subtitle)
              .font(.system(size: 11))
              .foregroundStyle(Studio.tertiary)
              .lineLimit(1)
              .truncationMode(.tail)
          }
        }
        Spacer(minLength: 12)
        trailing
      }
      .padding(.horizontal, Studio.cardPadding)
      .frame(height: resolvedHeight)
      if showsDivider {
        FormDivider()
      }
    }
  }
}

/// Interactive sidebar status indicator dot with a fast, non-clipping, non-focus-stealing
/// floating tooltip displaying the exact live status on hover.
struct SidebarStatusDot: View {
  let color: Color
  let dotSize: CGFloat
  let toneColor: Color
  let title: String
  let detail: String?

  init(color: Color, size: CGFloat = 7, toneColor: Color? = nil, title: String, detail: String? = nil) {
    self.color = color
    self.dotSize = size
    self.toneColor = toneColor ?? color
    self.title = title
    self.detail = detail
  }

  var body: some View {
    SidebarDotHoverBridge(
      dotColor: color,
      dotSize: dotSize,
      toneColor: toneColor,
      title: title,
      detail: detail
    )
    .frame(width: 20, height: 20)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(detail.map { "\(title)，\($0)" } ?? title)
  }
}

private struct SidebarDotHoverBridge: NSViewRepresentable {
  let dotColor: Color
  let dotSize: CGFloat
  let toneColor: Color
  let title: String
  let detail: String?

  func makeNSView(context: Context) -> SidebarDotNSView {
    let view = SidebarDotNSView()
    view.configure(
      dotColor: NSColor(dotColor), dotSize: dotSize,
      toneColor: toneColor, title: title, detail: detail)
    return view
  }

  func updateNSView(_ view: SidebarDotNSView, context: Context) {
    view.configure(
      dotColor: NSColor(dotColor), dotSize: dotSize,
      toneColor: toneColor, title: title, detail: detail)
  }
}

private final class SidebarDotNSView: NSView {
  private var dotColor: NSColor = .systemGreen
  private var dotSize: CGFloat = 7
  private var toneColor: Color = Studio.green
  private var tooltipTitle = ""
  private var tooltipDetail: String?
  private var trackingArea: NSTrackingArea?
  private var hovered = false

  override var isFlipped: Bool { true }

  func configure(
    dotColor: NSColor, dotSize: CGFloat, toneColor: Color, title: String, detail: String?
  ) {
    self.dotColor = dotColor
    self.dotSize = dotSize
    self.toneColor = toneColor
    self.tooltipTitle = title
    self.tooltipDetail = detail
    needsDisplay = true
    if hovered {
      FloatingStatusTooltip.shared.show(
        anchoredTo: self, toneColor: toneColor, title: title, detail: detail, instant: true)
    }
  }

  override func draw(_ dirtyRect: NSRect) {
    let x = (bounds.width - dotSize) / 2
    let y = (bounds.height - dotSize) / 2
    let path = NSBezierPath(ovalIn: NSRect(x: x, y: y, width: dotSize, height: dotSize))
    dotColor.setFill()
    path.fill()
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let existing = trackingArea { removeTrackingArea(existing) }
    let area = NSTrackingArea(
      rect: bounds,
      options: [.mouseEnteredAndExited, .activeInKeyWindow, .activeAlways, .inVisibleRect],
      owner: self, userInfo: nil)
    addTrackingArea(area)
    trackingArea = area
  }

  override func mouseEntered(with event: NSEvent) {
    hovered = true
    FloatingStatusTooltip.shared.scheduleShow(
      anchoredTo: self, toneColor: toneColor, title: tooltipTitle, detail: tooltipDetail)
  }

  override func mouseExited(with event: NSEvent) {
    hovered = false
    FloatingStatusTooltip.shared.hide(for: self)
  }

  override func mouseDown(with event: NSEvent) {
    FloatingStatusTooltip.shared.hide(for: self)
    super.mouseDown(with: event)
  }

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    if newWindow == nil && hovered {
      hovered = false
      FloatingStatusTooltip.shared.hide(for: self)
    }
    super.viewWillMove(toWindow: newWindow)
  }
}

struct HoverBreakdownItem: Equatable {
  let color: Color
  let label: String
  let value: String
}

/// Attaches a non-clipping, non-focus-stealing floating breakdown tooltip positioned cleanly above
/// any view (such as a KPI tile) on hover.
struct HoverBreakdownOverlay: View {
  let items: [HoverBreakdownItem]
  var onHoverChange: ((Bool) -> Void)? = nil

  var body: some View {
    HoverBreakdownBridge(items: items, onHoverChange: onHoverChange)
  }
}

private struct HoverBreakdownBridge: NSViewRepresentable {
  let items: [HoverBreakdownItem]
  let onHoverChange: ((Bool) -> Void)?

  func makeNSView(context: Context) -> HoverBreakdownNSView {
    let view = HoverBreakdownNSView()
    view.configure(items: items, onHoverChange: onHoverChange)
    return view
  }

  func updateNSView(_ view: HoverBreakdownNSView, context: Context) {
    view.configure(items: items, onHoverChange: onHoverChange)
  }
}

private final class HoverBreakdownNSView: NSView {
  private var items: [HoverBreakdownItem] = []
  private var onHoverChange: ((Bool) -> Void)?
  private var trackingArea: NSTrackingArea?
  private var hovered = false

  override var isFlipped: Bool { true }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  func configure(items: [HoverBreakdownItem], onHoverChange: ((Bool) -> Void)?) {
    self.items = items
    self.onHoverChange = onHoverChange
    if hovered {
      if items.isEmpty {
        FloatingStatusTooltip.shared.hide(for: self)
      } else {
        FloatingStatusTooltip.shared.showBreakdown(anchoredTo: self, items: items, instant: true)
      }
    }
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let existing = trackingArea { removeTrackingArea(existing) }
    let area = NSTrackingArea(
      rect: bounds,
      options: [.mouseEnteredAndExited, .activeInKeyWindow, .activeAlways, .inVisibleRect],
      owner: self, userInfo: nil)
    addTrackingArea(area)
    trackingArea = area
  }

  override func mouseEntered(with event: NSEvent) {
    hovered = true
    onHoverChange?(true)
    guard !items.isEmpty else { return }
    FloatingStatusTooltip.shared.scheduleShowBreakdown(anchoredTo: self, items: items)
  }

  override func mouseExited(with event: NSEvent) {
    hovered = false
    onHoverChange?(false)
    FloatingStatusTooltip.shared.hide(for: self)
  }

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    if newWindow == nil && hovered {
      hovered = false
      onHoverChange?(false)
      FloatingStatusTooltip.shared.hide(for: self)
    }
    super.viewWillMove(toWindow: newWindow)
  }
}

private final class FloatingStatusTooltip {
  enum Placement { case trailing, above }

  static let shared = FloatingStatusTooltip()
  private var panel: NSPanel?
  private weak var ownerView: NSView?
  private var showWork: DispatchWorkItem?
  private var lastHideAt = Date.distantPast

  func scheduleShow(anchoredTo view: NSView, toneColor: Color, title: String, detail: String?) {
    showWork?.cancel()
    ownerView = view
    // Skip delay when moving directly between adjacent indicator dots (emil-design-eng).
    let instant = Date().timeIntervalSince(lastHideAt) < 0.35 || (panel?.isVisible == true)
    if instant {
      show(anchoredTo: view, toneColor: toneColor, title: title, detail: detail, instant: true)
      return
    }
    let work = DispatchWorkItem { [weak self, weak view] in
      MainActor.assumeIsolated {
        guard let self, let view, self.ownerView === view else { return }
        self.show(anchoredTo: view, toneColor: toneColor, title: title, detail: detail, instant: false)
      }
    }
    showWork = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.14, execute: work)
  }

  func scheduleShowBreakdown(anchoredTo view: NSView, items: [HoverBreakdownItem]) {
    showWork?.cancel()
    ownerView = view
    let instant = Date().timeIntervalSince(lastHideAt) < 0.35 || (panel?.isVisible == true)
    if instant {
      showBreakdown(anchoredTo: view, items: items, instant: true)
      return
    }
    let work = DispatchWorkItem { [weak self, weak view] in
      MainActor.assumeIsolated {
        guard let self, let view, self.ownerView === view else { return }
        self.showBreakdown(anchoredTo: view, items: items, instant: false)
      }
    }
    showWork = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.14, execute: work)
  }

  func show(anchoredTo view: NSView, toneColor: Color, title: String, detail: String?, instant: Bool) {
    present(
      content: AnyView(TooltipBubbleView(toneColor: toneColor, title: title, detail: detail)),
      anchoredTo: view, placement: .trailing, instant: instant)
  }

  func showBreakdown(anchoredTo view: NSView, items: [HoverBreakdownItem], instant: Bool) {
    present(
      content: AnyView(BreakdownTooltipBubbleView(items: items)),
      anchoredTo: view, placement: .above, instant: instant)
  }

  private func present(content: AnyView, anchoredTo view: NSView, placement: Placement, instant: Bool) {
    guard let parentWindow = view.window else { return }
    let hosting = NSHostingView(rootView: content)
    hosting.layoutSubtreeIfNeeded()
    let size = hosting.fittingSize
    hosting.sizingOptions = []
    hosting.safeAreaRegions = []
    hosting.frame = NSRect(origin: .zero, size: size)

    let p: NSPanel
    if let existing = panel {
      p = existing
    } else {
      let created = NSPanel(
        contentRect: NSRect(origin: .zero, size: size),
        styleMask: [.borderless, .nonactivatingPanel],
        backing: .buffered, defer: false)
      created.minSize = NSSize(width: 1, height: 1)
      created.isOpaque = false
      created.backgroundColor = .clear
      created.hasShadow = true
      created.ignoresMouseEvents = true
      created.level = .floating
      created.collectionBehavior = [.canJoinAllSpaces, .transient]
      created.isReleasedWhenClosed = false
      panel = created
      p = created
    }

    p.minSize = NSSize(width: 1, height: 1)
    p.contentView = hosting
    let rectInWindow = view.convert(view.bounds, to: nil)
    let screenRect = parentWindow.convertToScreen(rectInWindow)
    var origin: NSPoint
    switch placement {
    case .trailing:
      origin = NSPoint(
        x: round(screenRect.maxX + 8),
        y: round(screenRect.midY - size.height / 2))
    case .above:
      origin = NSPoint(
        x: round(screenRect.midX - size.width / 2),
        y: round(screenRect.maxY + 8))
      if let visible = parentWindow.screen?.visibleFrame {
        origin.x = min(max(origin.x, visible.minX + 8), visible.maxX - size.width - 8)
      }
    }
    p.setFrame(NSRect(origin: origin, size: size), display: true)

    if !p.isVisible {
      p.alphaValue = instant ? 1 : 0
      p.orderFront(nil)
      if !instant {
        NSAnimationContext.runAnimationGroup { ctx in
          ctx.duration = 0.13
          ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
          p.animator().alphaValue = 1
        }
      }
    } else {
      p.alphaValue = 1
    }
  }

  func hide(for view: NSView) {
    guard ownerView === view else { return }
    showWork?.cancel()
    showWork = nil
    ownerView = nil
    lastHideAt = Date()
    panel?.orderOut(nil)
  }
}

private struct BreakdownTooltipBubbleView: View {
  let items: [HoverBreakdownItem]

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      ForEach(Array(items.enumerated()), id: \.offset) { _, item in
        HStack(spacing: 8) {
          Circle()
            .fill(item.color)
            .frame(width: 6, height: 6)
          Text(item.label)
            .font(.system(size: 11.5))
            .foregroundStyle(Studio.secondary)
            .lineLimit(1)
          Spacer(minLength: 16)
          Text(item.value)
            .font(.system(size: 11.5, weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(Studio.white)
            .lineLimit(1)
        }
      }
    }
    .fixedSize(horizontal: true, vertical: true)
    .padding(.horizontal, 12)
    .padding(.vertical, 8)
    .background(
      Color(red: 0.145, green: 0.149, blue: 0.176),
      in: RoundedRectangle(cornerRadius: Studio.Radius.tile, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: Studio.Radius.tile, style: .continuous)
        .strokeBorder(Color(red: 0.255, green: 0.267, blue: 0.310), lineWidth: 1))
    .padding(4)
  }
}

private struct TooltipBubbleView: View {
  let toneColor: Color
  let title: String
  let detail: String?

  var body: some View {
    HStack(alignment: detail == nil ? .center : .top, spacing: 8) {
      Circle()
        .fill(toneColor)
        .frame(width: 6, height: 6)
        .padding(.top, detail == nil ? 0 : 4)
      VStack(alignment: .leading, spacing: 4) {
        Text(title)
          .font(.system(size: 11.5, weight: .semibold))
          .foregroundStyle(Studio.white)
          .lineLimit(1)
        if let detail, !detail.isEmpty {
          Text(detail)
            .font(.system(size: 11))
            .foregroundStyle(Studio.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      .frame(maxWidth: 224, alignment: .leading)
    }
    .fixedSize(horizontal: true, vertical: true)
    .padding(.horizontal, 12)
    .padding(.vertical, 8)
    .background(
      Color(red: 0.145, green: 0.149, blue: 0.176),
      in: RoundedRectangle(cornerRadius: Studio.Radius.tile, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: Studio.Radius.tile, style: .continuous)
        .strokeBorder(Color(red: 0.255, green: 0.267, blue: 0.310), lineWidth: 1))
    .padding(4)
  }
}
