// Adapted from dji-vibe-mic's USB input path (MIT, © 2026 Misakago).
import AppKit
import IOKit
import IOKit.hid
import RemoteCore

@MainActor
final class Receiver {
    private static let vendor = 0x2ca3
    private static let product = 0x4015
    private let status: (DeviceStatus) -> Void
    private let tap: () -> Void
    private let press: (Bool) -> Void
    private var timer: Timer?
    private var manager: IOHIDManager?
    private var source: IOHIDDevice?
    private var port: UInt32?
    private var pulse = Pulse()
    private var origin: (pid: pid_t, time: Int)?
    private var lastStatus: DeviceStatus?
    private var activeButtons: Set<UInt32> = []

    init(
        status: @escaping (DeviceStatus) -> Void,
        tap: @escaping () -> Void,
        press: @escaping (Bool) -> Void = { _ in }
    ) {
        self.status = status
        self.tap = tap
        self.press = press
    }

    func start() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
        refresh()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        close()
        lastStatus = nil
    }

    isolated deinit { stop() }

    private func report(_ value: DeviceStatus) {
        guard lastStatus != value else { return }
        lastStatus = value
        status(value)
    }

    private enum Inventory: Equatable {
        case none, multiple, unavailable, single(UInt32)
    }

    // Enumerate USB hosts first so a second receiver is never seized for discovery.
    private static func inventory() -> Inventory {
        let filter: [String: Any] = [
            kIOProviderClassKey: "IOUSBHostDevice",
            kIOPropertyMatchKey: ["idVendor": vendor, "idProduct": product],
        ]
        var iterator: io_iterator_t = IO_OBJECT_NULL
        guard IOServiceGetMatchingServices(kIOMainPortDefault, filter as CFDictionary, &iterator) == KERN_SUCCESS
        else { return .unavailable }
        defer { IOObjectRelease(iterator) }
        let device = IOIteratorNext(iterator)
        guard device != IO_OBJECT_NULL else { return .none }
        defer { IOObjectRelease(device) }
        let second = IOIteratorNext(iterator)
        if second != IO_OBJECT_NULL { IOObjectRelease(second); return .multiple }
        guard IOIteratorIsValid(iterator) != 0,
            let id = IORegistryEntryCreateCFProperty(device, "locationID" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? NSNumber, id.uint32Value != 0
        else { return .unavailable }
        return .single(id.uint32Value)
    }

    private func refresh() {
        guard timer != nil else { return }
        guard IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted else {
            close()
            report(.inputMonitoring)
            return
        }
        switch Self.inventory() {
        case .none: close(); report(.waitingForReceiver)
        case .multiple: close(); report(.multipleReceivers)
        case .unavailable: close(); report(.unavailable)
        case .single(let location):
            guard port != location || source == nil else { return }
            close()
            open(location)
        }
    }

    private func open(_ location: UInt32) {
        let hid = IOHIDManagerCreate(kCFAllocatorDefault, 0)
        let filter: [String: Any] = [
            kIOHIDVendorIDKey: Self.vendor, kIOHIDProductIDKey: Self.product,
            kIOHIDLocationIDKey: location, kIOHIDTransportKey: "USB",
            kIOHIDPrimaryUsagePageKey: 12, kIOHIDPrimaryUsageKey: 1,
        ]
        IOHIDManagerSetDeviceMatching(hid, filter as CFDictionary)
        IOHIDManagerSetInputValueMatchingMultiple(hid, [0xe9, 0xea].map {
            [kIOHIDElementUsagePageKey: 12, kIOHIDElementUsageKey: $0]
        } as CFArray)
        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(hid, { context, result, _, device in
            guard let context else { return }
            MainActor.assumeIsolated {
                let owner = Unmanaged<Receiver>.fromOpaque(context).takeUnretainedValue()
                guard owner.manager != nil, owner.source == nil else { return }
                guard result == kIOReturnSuccess else { owner.failed(); return }
                owner.source = device
                owner.pulse.reset(at: Receiver.now)
                owner.report(.connected)
            }
        }, context)
        IOHIDManagerRegisterDeviceRemovalCallback(hid, { context, _, _, device in
            guard let context else { return }
            MainActor.assumeIsolated {
                let owner = Unmanaged<Receiver>.fromOpaque(context).takeUnretainedValue()
                guard owner.source == device else { return }
                owner.source = nil
                owner.origin = nil
                owner.clearPress()
                owner.report(.waitingForReceiver)
            }
        }, context)
        IOHIDManagerRegisterInputValueCallback(hid, { context, result, _, value in
            guard let context else { return }
            MainActor.assumeIsolated {
                let owner = Unmanaged<Receiver>.fromOpaque(context).takeUnretainedValue()
                guard result == kIOReturnSuccess else { owner.failed(); return }
                owner.handle(value)
            }
        }, context)
        manager = hid
        port = location
        IOHIDManagerScheduleWithRunLoop(hid, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        guard IOHIDManagerOpen(hid, IOOptionBits(kIOHIDOptionsTypeSeizeDevice)) == kIOReturnSuccess else {
            close()
            report(.retrying)
            return
        }
        if source == nil { report(.connecting) }
    }

    private func failed() {
        source = nil
        origin = nil
        clearPress()
        report(.retrying)
    }

    private func close() {
        source = nil
        origin = nil
        port = nil
        clearPress()
        guard let manager else { return }
        self.manager = nil
        IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
    }

    private func clearPress() {
        guard !activeButtons.isEmpty else { return }
        activeButtons.removeAll()
        press(false)
    }

    private static let clockScale: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return Double(info.numer) / Double(info.denom) / 1_000_000
    }()
    private static var now: Int { Int(Double(mach_absolute_time()) * clockScale) }

    private func handle(_ value: IOHIDValue) {
        let element = IOHIDValueGetElement(value)
        guard let source, let port, IOHIDElementGetDevice(element) == source else { return }
        let page = IOHIDElementGetUsagePage(element)
        let usage = IOHIDElementGetUsage(element)
        let pressed = IOHIDValueGetIntegerValue(value) != 0
        if page == 12 && (usage == 0xe9 || usage == 0xea) {
            let wasPressed = !activeButtons.isEmpty
            if pressed { activeButtons.insert(usage) } else { activeButtons.remove(usage) }
            let nowPressed = !activeButtons.isEmpty
            if wasPressed != nowPressed { press(nowPressed) }
        }
        let timestamp = IOHIDValueGetTimeStamp(value)
        let time = timestamp == 0 ? Self.now : Int(Double(timestamp) * Self.clockScale)
        guard let edge = pulse.receive(
            page: page, usage: usage,
            pressed: pressed, at: time, now: Self.now
        ) else { return }
        let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier
        switch edge {
        case .down:
            origin = pid.map { ($0, time) }
        case .tap:
            defer { origin = nil }
            guard let origin, origin.pid == pid, Self.inventory() == .single(port) else { return }
            let elapsed = Double(Self.now - origin.time + 1) / 1000
            let events: [CGEventType] = [
                .leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown, .keyUp, .flagsChanged, .scrollWheel,
            ]
            guard events.allSatisfy({
                CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) > elapsed
            }) else { return }
            tap()
        }
    }
}
