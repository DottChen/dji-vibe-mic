import CoreGraphics

/// Physical left/right modifier keys on macOS keyboards (distinct virtual keycodes & NX_DEVICE side bits).
public struct SidedModifiers: OptionSet, Codable, Hashable, Sendable {
    public let rawValue: UInt16

    public init(rawValue: UInt16) {
        self.rawValue = rawValue
    }

    public static let leftControl  = SidedModifiers(rawValue: 1 << 0)  // keyCode 59, NX_DEVICELCTLKEYMASK 0x0001
    public static let rightControl = SidedModifiers(rawValue: 1 << 1)  // keyCode 62, NX_DEVICERCTLKEYMASK 0x2000
    public static let leftOption   = SidedModifiers(rawValue: 1 << 2)  // keyCode 58, NX_DEVICELALTKEYMASK 0x0020
    public static let rightOption  = SidedModifiers(rawValue: 1 << 3)  // keyCode 61, NX_DEVICERALTKEYMASK 0x0040
    public static let leftShift    = SidedModifiers(rawValue: 1 << 4)  // keyCode 56, NX_DEVICELSHIFTKEYMASK 0x0002
    public static let rightShift   = SidedModifiers(rawValue: 1 << 5)  // keyCode 60, NX_DEVICERSHIFTKEYMASK 0x0004
    public static let leftCommand  = SidedModifiers(rawValue: 1 << 6)  // keyCode 55, NX_DEVICELCMDKEYMASK 0x0008
    public static let rightCommand = SidedModifiers(rawValue: 1 << 7)  // keyCode 54, NX_DEVICERCMDKEYMASK 0x0010
    public static let fn           = SidedModifiers(rawValue: 1 << 8)  // keyCode 63, .maskSecondaryFn

    public static let allValid: SidedModifiers = [
        .leftControl, .rightControl,
        .leftOption, .rightOption,
        .leftShift, .rightShift,
        .leftCommand, .rightCommand,
        .fn,
    ]

    public struct Spec: Sendable {
        public let bit: SidedModifiers
        public let keyCode: CGKeyCode
        public let flag: CGEventFlags
        public let deviceBit: UInt64
        public let isRight: Bool
    }

    public static let specs: [Spec] = [
        Spec(bit: .leftControl,  keyCode: 59, flag: .maskControl,     deviceBit: 0x0001, isRight: false),
        Spec(bit: .rightControl, keyCode: 62, flag: .maskControl,     deviceBit: 0x2000, isRight: true),
        Spec(bit: .leftOption,   keyCode: 58, flag: .maskAlternate,   deviceBit: 0x0020, isRight: false),
        Spec(bit: .rightOption,  keyCode: 61, flag: .maskAlternate,   deviceBit: 0x0040, isRight: true),
        Spec(bit: .leftShift,    keyCode: 56, flag: .maskShift,       deviceBit: 0x0002, isRight: false),
        Spec(bit: .rightShift,   keyCode: 60, flag: .maskShift,       deviceBit: 0x0004, isRight: true),
        Spec(bit: .leftCommand,  keyCode: 55, flag: .maskCommand,     deviceBit: 0x0008, isRight: false),
        Spec(bit: .rightCommand, keyCode: 54, flag: .maskCommand,     deviceBit: 0x0010, isRight: true),
        Spec(bit: .fn,           keyCode: 63, flag: .maskSecondaryFn, deviceBit: 0x0000, isRight: false),
    ]

    public static func spec(forKeyCode keyCode: CGKeyCode) -> Spec? {
        specs.first { $0.keyCode == keyCode }
    }

    public static func from(keyCode: CGKeyCode) -> SidedModifiers? {
        spec(forKeyCode: keyCode)?.bit
    }

    /// Reads exact physical left/right bits from raw CGEventFlags (including IOLLEvent.h NX_DEVICE bits).
    public static func fromRawEventFlags(_ raw: UInt64) -> SidedModifiers {
        var result: SidedModifiers = []
        for spec in specs where spec.deviceBit != 0 {
            if raw & spec.deviceBit != 0 {
                result.insert(spec.bit)
            }
        }
        let flags = CGEventFlags(rawValue: raw)
        if flags.contains(.maskControl), result.intersection([.leftControl, .rightControl]).isEmpty {
            result.insert(.leftControl)
        }
        if flags.contains(.maskAlternate), result.intersection([.leftOption, .rightOption]).isEmpty {
            result.insert(.leftOption)
        }
        if flags.contains(.maskShift), result.intersection([.leftShift, .rightShift]).isEmpty {
            result.insert(.leftShift)
        }
        if flags.contains(.maskCommand), result.intersection([.leftCommand, .rightCommand]).isEmpty {
            result.insert(.leftCommand)
        }
        if flags.contains(.maskSecondaryFn) {
            result.insert(.fn)
        }
        return result
    }

    /// Standard left-side fallback when upgrading legacy unsided `CGEventFlags`.
    public static func defaultLeft(from flags: CGEventFlags) -> SidedModifiers {
        var out: SidedModifiers = []
        if flags.contains(.maskControl) { out.insert(.leftControl) }
        if flags.contains(.maskAlternate) { out.insert(.leftOption) }
        if flags.contains(.maskShift) { out.insert(.leftShift) }
        if flags.contains(.maskCommand) { out.insert(.leftCommand) }
        if flags.contains(.maskSecondaryFn) { out.insert(.fn) }
        return out
    }

    public var activeSpecs: [Spec] {
        Self.specs.filter { contains($0.bit) }
    }

    public var eventFlags: CGEventFlags {
        activeSpecs.reduce([]) { $0.union($1.flag) }
    }

    public var deviceSideBits: UInt64 {
        activeSpecs.reduce(0) { $0 | $1.deviceBit }
    }

    public var count: Int {
        activeSpecs.count
    }
}

public struct Shortcut: Codable, Hashable, Sendable {
    public let key: CGKeyCode
    public let modifiers: UInt64
    /// Non-zero when exact physical left/right modifier sides were recorded; `0` preserves legacy unsided shortcuts.
    public let sidedModifiers: UInt16
    /// Consecutive tap count (`1` = single tap, `2` = double-tap standalone modifier or F-key).
    public let tapCount: UInt8

    public static let modifierChordKey: CGKeyCode = .max
    public static let mask: CGEventFlags = [.maskControl, .maskAlternate, .maskShift, .maskCommand]
    public static let fullModifierMask: CGEventFlags = mask.union(.maskSecondaryFn)
    public static let modifierKeys: [(CGKeyCode, CGEventFlags)] = [
        (59, .maskControl), (58, .maskAlternate), (56, .maskShift), (55, .maskCommand),
        (62, .maskControl), (61, .maskAlternate), (60, .maskShift), (54, .maskCommand), (63, .maskSecondaryFn),
    ]

    /// Function keys (F1–F20) — macOS implicitly sets `.maskSecondaryFn` when pressed on laptops.
    public static let functionKeyCodes: Set<UInt16> = [
        64, 79, 80, 90, 96, 97, 98, 99, 100, 101, 103, 105, 106, 107, 109, 111, 113, 118, 120, 122,
    ]
    /// Navigation keys whose hardware events implicitly include `.maskSecondaryFn` on macOS.
    public static let implicitFnKeyCodes: Set<UInt16> = functionKeyCodes.union([
        114, 115, 116, 117, 119, 121, 123, 124, 125, 126,
    ])
    /// Numpad keys (0–9, ., *, +, Clear, /, Enter, -, =).
    public static let numpadKeyCodes: Set<UInt16> = [
        65, 67, 69, 71, 75, 76, 78, 81, 82, 83, 84, 85, 86, 87, 88, 89, 91, 92,
    ]
    /// Standalone non-modifier keys safe to trigger without a modifier (special, function, navigation, numpad).
    public static let standaloneAllowedKeys: Set<UInt16> =
        implicitFnKeyCodes
        .union(numpadKeyCodes)
        .union([36, 48, 49, 51, 53])

    public init(_ key: CGKeyCode, _ flags: CGEventFlags = [], tapCount: UInt8 = 1) {
        self.key = key
        self.modifiers = flags.intersection(Self.mask).rawValue
        self.sidedModifiers = 0
        self.tapCount = tapCount
    }

    public init(_ key: CGKeyCode, sided: SidedModifiers, tapCount: UInt8 = 1) {
        let clean = sided.intersection(.allValid)
        self.key = key
        self.sidedModifiers = clean.rawValue
        self.modifiers = clean.eventFlags.rawValue
        self.tapCount = tapCount
    }

    public static func doubleTap(_ key: CGKeyCode) -> Shortcut {
        Shortcut(key, tapCount: 2)
    }

    public static func modifierChord(_ flags: CGEventFlags) -> Shortcut {
        Shortcut(modifierChordKey, flags)
    }

    public static func modifierChord(sided: SidedModifiers) -> Shortcut {
        Shortcut(modifierChordKey, sided: sided)
    }

    private enum CodingKeys: String, CodingKey {
        case key, modifiers, sidedModifiers, tapCount
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = try c.decode(CGKeyCode.self, forKey: .key)
        modifiers = try c.decode(UInt64.self, forKey: .modifiers)
        sidedModifiers = (try? c.decode(UInt16.self, forKey: .sidedModifiers)) ?? 0
        tapCount = (try? c.decode(UInt8.self, forKey: .tapCount)) ?? 1
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(key, forKey: .key)
        try c.encode(modifiers, forKey: .modifiers)
        if sidedModifiers != 0 {
            try c.encode(sidedModifiers, forKey: .sidedModifiers)
        }
        if tapCount != 1 {
            try c.encode(tapCount, forKey: .tapCount)
        }
    }

    public var flags: CGEventFlags { CGEventFlags(rawValue: modifiers) }
    public var sided: SidedModifiers { SidedModifiers(rawValue: sidedModifiers) }
    public var hasExplicitSides: Bool { sidedModifiers != 0 }
    public var isDoubleTap: Bool { tapCount == 2 }
    public var isModifierChord: Bool { key == Self.modifierChordKey }
    public var standalone: CGEventFlags? { Self.modifierKeys.first { $0.0 == key }?.1 }
    public var isFunctionKey: Bool { !isModifierChord && Self.functionKeyCodes.contains(key) }
    public var supportsDoubleTap: Bool {
        !isModifierChord && modifiers == 0 && sidedModifiers == 0
            && (standalone != nil || isFunctionKey)
    }
    public var usesFn: Bool { key == 63 || flags.contains(.maskSecondaryFn) || sided.contains(.fn) }

    /// Effective physical modifiers used when emitting key strokes (preserves L/R when recorded).
    public var effectiveSidedModifiers: SidedModifiers {
        if sidedModifiers != 0 {
            return sided.intersection(.allValid)
        }
        return SidedModifiers.defaultLeft(from: flags)
    }

    public static func standard(_ gesture: TapAction) -> Shortcut {
        switch gesture {
        case .dictate: Shortcut(63)  // Fn
        case .send: Shortcut(36)  // Return
        case .undo: Shortcut(6, .maskCommand)  // Z
        }
    }

    public var valid: Bool {
        guard tapCount == 1 || tapCount == 2 else { return false }
        if sidedModifiers != 0 {
            guard sided.isSubset(of: .allValid) else { return false }
            guard flags == sided.eventFlags else { return false }
        } else {
            guard flags.isSubset(of: Self.mask) else { return false }
        }
        if isDoubleTap {
            guard supportsDoubleTap else { return false }
        }
        if isModifierChord {
            return effectiveSidedModifiers.count >= 2
        }
        guard key < 128, key != 57 else { return false }
        if standalone != nil {
            return flags.isEmpty && sidedModifiers == 0
        }
        // Any key (letters A-Z, digits 0-9, punctuation, numpad, F1-F20, nav) is valid with any modifier(s);
        // standalone special/function/navigation/numpad keys are also valid without modifiers.
        return !effectiveSidedModifiers.isEmpty || Self.standaloneAllowedKeys.contains(key)
    }

    public struct Stroke: Equatable, Sendable {
        public let key: CGKeyCode
        public let pressed: Bool
        public let flags: CGEventFlags
        public let modifier: Bool
        public let deviceBits: UInt64

        public init(
            key: CGKeyCode,
            pressed: Bool,
            flags: CGEventFlags,
            modifier: Bool,
            deviceBits: UInt64 = 0
        ) {
            self.key = key
            self.pressed = pressed
            self.flags = flags
            self.modifier = modifier
            self.deviceBits = deviceBits
        }
    }

    /// A complete balanced key sequence with exact physical left/right keycodes and NX_DEVICE side bits.
    public var strokes: [Stroke] {
        guard valid else { return [] }
        if let standalone {
            let sideBit = SidedModifiers.spec(forKeyCode: key)?.deviceBit ?? 0
            let single = [
                Stroke(key: key, pressed: true, flags: standalone, modifier: true, deviceBits: sideBit),
                Stroke(key: key, pressed: false, flags: [], modifier: true, deviceBits: 0),
            ]
            return isDoubleTap ? single + single : single
        }
        let chordSpecs = effectiveSidedModifiers.activeSpecs
        var pressed: SidedModifiers = []
        var result: [Stroke] = []
        for spec in chordSpecs {
            pressed.insert(spec.bit)
            result.append(
                Stroke(
                    key: spec.keyCode, pressed: true, flags: pressed.eventFlags,
                    modifier: true, deviceBits: pressed.deviceSideBits))
        }
        if !isModifierChord {
            let activeFlags = pressed.eventFlags
            let activeBits = pressed.deviceSideBits
            let tap = [
                Stroke(
                    key: key, pressed: true, flags: activeFlags,
                    modifier: false, deviceBits: activeBits),
                Stroke(
                    key: key, pressed: false, flags: activeFlags,
                    modifier: false, deviceBits: activeBits),
            ]
            result.append(contentsOf: isDoubleTap ? tap + tap : tap)
        }
        for spec in chordSpecs.reversed() {
            pressed.remove(spec.bit)
            result.append(
                Stroke(
                    key: spec.keyCode, pressed: false, flags: pressed.eventFlags,
                    modifier: true, deviceBits: pressed.deviceSideBits))
        }
        return result
    }
}
