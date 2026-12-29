import RemoteCore

@main
struct PulseTests {
    static func main() {
        var pulse = Pulse()
        func edge(_ pressed: Bool, _ time: Int, usage: UInt32 = 0xe9, page: UInt32 = 12,
                  lag: Int = 0) -> Pulse.Edge? {
            pulse.receive(page: page, usage: usage, pressed: pressed, at: time, now: time + lag)
        }

        precondition(edge(true, 0, page: 7) == nil)
        precondition(edge(true, 1, usage: 0xe2) == nil)
        precondition(edge(false, 2) == nil)
        precondition(edge(true, 10) == .down)
        precondition(edge(true, 10, usage: 0xea) == nil)
        precondition(edge(true, 12) == nil)
        precondition(edge(false, 20) == nil)
        precondition(edge(false, 21, usage: 0xea) == .tap)
        precondition(edge(false, 25) == nil)

        for t in [30, 100, 200, 339] {
            precondition(edge(true, t) == nil)
            precondition(edge(false, t + 1) == nil)
        }
        precondition(edge(true, 341) == .down)
        precondition(edge(false, 1040) == .tap)
        precondition(edge(true, 1400) == .down)
        precondition(edge(false, 2100) == nil)

        precondition(edge(true, 2600) == .down)
        pulse.reset(at: 2601)
        precondition(edge(false, 2602) == nil)
        precondition(edge(true, 3000) == nil)
        precondition(edge(false, 3050) == nil)
        precondition(edge(true, 3430) == .down)
        precondition(edge(false, 3450, lag: 170) == nil)
        precondition(edge(true, 4100) == .down)
        precondition(edge(false, 4099) == nil)
        precondition(edge(true, 4600, lag: -2) == nil)
        precondition(edge(false, 4601) == nil)
        precondition(edge(true, 5100, usage: 0xea) == .down)
        precondition(edge(false, 5101, usage: 0xea) == .tap)
        print("Pulse tests passed")
    }
}
