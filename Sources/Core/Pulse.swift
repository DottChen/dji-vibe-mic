// Adapted from dji-vibe-mic's Shutter and Clicks (MIT, © 2026 Misakago).
/// HID timestamps and host time are monotonic milliseconds.
public struct Pulse: Sendable {
    public enum Edge: Equatable, Sendable {
        case down
        case tap
    }

    private var active: Set<UInt32> = []
    private var down: Int?
    private var last = 0
    private var quietUntil = 0
    private var debounceUntil = 0

    public init() {}

    public mutating func reset(at now: Int) {
        self = Pulse()
        quietUntil = now + 430
    }

    public mutating func receive(page: UInt32, usage: UInt32, pressed: Bool, at time: Int, now: Int) -> Edge? {
        guard page == 12, usage == 0xe9 || usage == 0xea else { return nil }
        guard time >= last, time <= now + 1, now - time < 170 else {
            reset(at: now)
            return nil
        }
        last = time
        let wasDown = !active.isEmpty
        if pressed { active.insert(usage) } else { active.remove(usage) }
        guard wasDown != !active.isEmpty else { return nil }

        if pressed {
            if time < quietUntil { quietUntil = time + 430; return nil }
            // A duplicate burst must not keep pushing the next valid tap back.
            guard time >= debounceUntil else { return nil }
            down = time
            return .down
        }
        guard let start = down else { return nil }
        down = nil
        guard time - start < 700 else { quietUntil = time + 430; return nil }
        debounceUntil = time + 320
        return .tap
    }
}
