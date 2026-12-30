import CoreAudio
import Foundation

/// Decides when to change the system input. A manual choice made while the receiver
/// stays connected always wins.
struct InputSwitch {
  private(set) var previous: String?
  private var present = false
  private var selected = false

  /// Returns the device to select, or nil to leave the system setting alone.
  mutating func update(mic: String?, current: String?) -> String? {
    guard let mic else {
      let restore = present && selected ? previous : nil
      present = false
      selected = false
      if restore == nil { previous = current }
      return restore == current ? nil : restore
    }
    if current != mic { previous = current }
    let arrived = !present
    present = true
    selected = arrived || current == mic
    return arrived && current != mic ? mic : nil
  }
}

final class MicInput {
  private var state = InputSwitch()
  private var pending: DispatchWorkItem?
  private var listener: AudioObjectPropertyListenerBlock?
  private static let system = AudioObjectID(kAudioObjectSystemObject)
  private static let watched = [
    kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultInputDevice,
  ]

  func setEnabled(_ enabled: Bool) {
    guard enabled != (listener != nil) else { return }
    if enabled {
      state = InputSwitch()
      let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
        MainActor.assumeIsolated { self?.schedule() }
      }
      listener = block
      for selector in Self.watched {
        var address = Self.address(selector)
        AudioObjectAddPropertyListenerBlock(Self.system, &address, .main, block)
      }
      evaluate()
    } else if let block = listener {
      for selector in Self.watched {
        var address = Self.address(selector)
        AudioObjectRemovePropertyListenerBlock(Self.system, &address, .main, block)
      }
      listener = nil
      pending?.cancel()
    }
  }

  // Unplugging changes the device list and the default separately. Wait for both.
  private func schedule() {
    pending?.cancel()
    let work = DispatchWorkItem { [weak self] in
      MainActor.assumeIsolated { self?.evaluate() }
    }
    pending = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: work)
  }

  private func evaluate() {
    let devices = Self.devices()
    guard
      let uid = state.update(mic: Self.receiver(in: devices), current: Self.currentInput()),
      var device = devices.first(where: { Self.string($0, kAudioDevicePropertyDeviceUID) == uid })
    else { return }
    var address = Self.address(kAudioHardwarePropertyDefaultInputDevice)
    let result = AudioObjectSetPropertyData(
      Self.system, &address, 0, nil, UInt32(MemoryLayout<AudioObjectID>.size), &device)
    mic3Log.notice("Default input change: \(result, privacy: .public)")
  }

  static func receiver(in devices: [AudioObjectID] = devices()) -> String? {
    devices.first {
      string($0, kAudioObjectPropertyManufacturer)?.hasPrefix("DJI") == true
        && string($0, kAudioObjectPropertyName) == "Wireless Mic Rx" && hasInput($0)
    }.flatMap { string($0, kAudioDevicePropertyDeviceUID) }
  }

  static func currentInput() -> String? {
    var address = address(kAudioHardwarePropertyDefaultInputDevice)
    var device = AudioObjectID(kAudioObjectUnknown)
    var size = UInt32(MemoryLayout<AudioObjectID>.size)
    guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &device) == noErr,
      device != kAudioObjectUnknown
    else { return nil }
    return string(device, kAudioDevicePropertyDeviceUID)
  }

  private static func address(
    _ selector: AudioObjectPropertySelector,
    _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
  ) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(
      mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
  }

  private static func devices() -> [AudioObjectID] {
    var address = address(kAudioHardwarePropertyDevices)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else {
      return []
    }
    var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
    guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else {
      return []
    }
    return Array(ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
  }

  private static func hasInput(_ device: AudioObjectID) -> Bool {
    var address = address(kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput)
    var size: UInt32 = 0
    return AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr && size > 0
  }

  private static func string(_ device: AudioObjectID, _ selector: AudioObjectPropertySelector)
    -> String?
  {
    var address = address(selector)
    var value: Unmanaged<CFString>?
    var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr else {
      return nil
    }
    return value?.takeRetainedValue() as String?
  }
}
