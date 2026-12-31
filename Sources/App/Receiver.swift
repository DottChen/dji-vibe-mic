// Adapted from dji-vibe-mic's USB input path (MIT, © 2026 Misakago).
import AppKit
import IOKit
import IOKit.hid
import RemoteCore

@MainActor
final class Receiver {
  private static let vendor = MicModel.djiVendorID
  private let status: (DeviceStatus) -> Void
  private let tap: () -> Void
  private let press: (Bool) -> Void
  private var timer: Timer?
  private var manager: IOHIDManager?
  private var source: IOHIDDevice?
  private var activeMatch: Match?
  private var pulse = Pulse()
  private var lastTriggerAt = 0
  private var lastStatus: DeviceStatus?
  private var activeButtons: Set<UInt32> = []

  struct Match: Equatable {
    let location: UInt32
    let product: Int
    let model: MicModel?
  }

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
    case none, multiple, unavailable, single(Match)
  }

  // Enumerate DJI USB receivers first so a second receiver is never seized for discovery.
  private static func inventory() -> Inventory {
    let filter: [String: Any] = [
      kIOProviderClassKey: "IOUSBHostDevice",
      kIOPropertyMatchKey: ["idVendor": vendor],
    ]
    var iterator: io_iterator_t = IO_OBJECT_NULL
    guard IOServiceGetMatchingServices(kIOMainPortDefault, filter as CFDictionary, &iterator)
      == KERN_SUCCESS
    else { return .unavailable }
    defer { IOObjectRelease(iterator) }

    var found: Match?
    while case let device = IOIteratorNext(iterator), device != IO_OBJECT_NULL {
      defer { IOObjectRelease(device) }
      func prop(_ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(device, key as CFString, kCFAllocatorDefault, 0)?
          .takeRetainedValue()
      }
      guard let product = (prop("idProduct") as? NSNumber)?.intValue else { continue }
      // Quad-channel Mic 3 does not support buttons and is handled by DeviceIssue.
      if product == MicModel.mic3QuadProductID { continue }
      let name = (prop("USB Product Name") as? String) ?? (prop("kUSBProductString") as? String) ?? ""
      let identified = MicModel.identifyUSB(vendor: vendor, product: product, name: name)
      guard identified.isReceiver else { continue }
      guard let location = (prop("locationID") as? NSNumber)?.uint32Value, location != 0 else {
        return .unavailable
      }
      guard found == nil else { return .multiple }
      found = Match(location: location, product: product, model: identified.model)
    }
    guard IOIteratorIsValid(iterator) != 0 else { return .unavailable }
    return found.map(Inventory.single) ?? .none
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
    case .single(let match):
      guard activeMatch != match || source == nil else { return }
      close()
      open(match)
    }
  }

  private func open(_ match: Match) {
    let hid = IOHIDManagerCreate(kCFAllocatorDefault, 0)
    let filter: [String: Any] = [
      kIOHIDVendorIDKey: Self.vendor, kIOHIDProductIDKey: match.product,
      kIOHIDLocationIDKey: match.location, kIOHIDTransportKey: "USB",
      kIOHIDPrimaryUsagePageKey: 12, kIOHIDPrimaryUsageKey: 1,
    ]
    IOHIDManagerSetDeviceMatching(hid, filter as CFDictionary)
    IOHIDManagerSetInputValueMatchingMultiple(
      hid,
      [0xe9, 0xea].map {
        [kIOHIDElementUsagePageKey: 12, kIOHIDElementUsageKey: $0]
      } as CFArray)
    let context = Unmanaged.passUnretained(self).toOpaque()
    IOHIDManagerRegisterDeviceMatchingCallback(
      hid,
      { context, result, _, device in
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
    IOHIDManagerRegisterDeviceRemovalCallback(
      hid,
      { context, _, _, device in
        guard let context else { return }
        MainActor.assumeIsolated {
          let owner = Unmanaged<Receiver>.fromOpaque(context).takeUnretainedValue()
          guard owner.source == device else { return }
          owner.source = nil
          owner.clearPress()
          owner.report(.waitingForReceiver)
        }
      }, context)
    IOHIDManagerRegisterInputValueCallback(
      hid,
      { context, result, _, value in
        guard let context else { return }
        MainActor.assumeIsolated {
          let owner = Unmanaged<Receiver>.fromOpaque(context).takeUnretainedValue()
          guard result == kIOReturnSuccess else { owner.failed(); return }
          owner.handle(value)
        }
      }, context)
    manager = hid
    activeMatch = match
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
    clearPress()
    report(.retrying)
  }

  private func close() {
    source = nil
    activeMatch = nil
    clearPress()
    guard let manager else { return }
    self.manager = nil
    IOHIDManagerUnscheduleFromRunLoop(
      manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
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
    guard let source, IOHIDElementGetDevice(element) == source else { return }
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
    let now = Self.now
    let time = timestamp == 0 ? now : Int(Double(timestamp) * Self.clockScale)
    guard
      let edge = pulse.receive(
        page: page, usage: usage,
        pressed: pressed, at: time, now: now
      )
    else { return }
    switch edge {
    case .down:
      guard now - lastTriggerAt >= 320 else { return }
      lastTriggerAt = now
      tap()
    case .tap:
      break
    }
  }
}
