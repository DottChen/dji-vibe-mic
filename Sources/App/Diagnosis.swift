import Foundation
import IOKit
import RemoteCore

/// Live snapshot of the attached DJI USB receiver's interfaces and compatibility.
nonisolated struct InterfaceHealth: Equatable, Sendable {
  let attached: Bool
  let productID: Int?
  let productName: String?
  let detectedModel: MicModel?
  let usbAudio: Bool
  let hidButtons: Bool
  let djiControl: Bool
  let channelCompatible: Bool
  let issue: DeviceIssue?

  var usbIDHex: String {
    guard let productID else { return "—" }
    return String(format: "2ca3:%04x", productID)
  }

  var allReady: Bool {
    guard attached, issue == nil else { return false }
    if detectedModel == .mic3 {
      return usbAudio && hidButtons && djiControl && channelCompatible
    }
    return usbAudio && hidButtons && channelCompatible
  }

  static let empty = InterfaceHealth(
    attached: false, productID: nil, productName: nil, detectedModel: nil,
    usbAudio: false, hidButtons: false, djiControl: false, channelCompatible: true, issue: nil)

  static let sampleMic3 = InterfaceHealth(
    attached: true, productID: MicModel.mic3StereoProductID, productName: "Wireless Mic Rx",
    detectedModel: .mic3, usbAudio: true, hidButtons: true, djiControl: true,
    channelCompatible: true, issue: nil)
}

/// Receiver states that look connected over USB but cannot work with this app.
nonisolated enum DeviceIssue: Equatable, CaseIterable, Sendable {
  case incomplete, quadChannel

  static let stereoProduct = MicModel.mic3StereoProductID
  static let quadProduct = MicModel.mic3QuadProductID

  /// A healthy receiver exposes audio (class 1) and buttons (class 3). An empty list
  /// means macOS has not published the interfaces yet, which is not a fault.
  static func classify(product: Int, interfaces: Set<Int>) -> DeviceIssue? {
    switch product {
    case quadProduct: .quadChannel
    case stereoProduct where !interfaces.isEmpty && !interfaces.isSuperset(of: [1, 3]): .incomplete
    default: nil
    }
  }

  /// Reads the I/O Registry only. It never opens the device.
  static func inspect() -> InterfaceHealth {
    let filter: [String: Any] = [
      kIOProviderClassKey: "IOUSBHostDevice",
      kIOPropertyMatchKey: ["idVendor": MicModel.djiVendorID],
    ]
    var devices: io_iterator_t = IO_OBJECT_NULL
    guard
      IOServiceGetMatchingServices(kIOMainPortDefault, filter as CFDictionary, &devices)
        == KERN_SUCCESS
    else { return .empty }
    defer { IOObjectRelease(devices) }

    var fallback: InterfaceHealth?
    while case let device = IOIteratorNext(devices), device != IO_OBJECT_NULL {
      defer { IOObjectRelease(device) }
      guard let product = number(device, "idProduct") else { continue }
      let name = string(device, "USB Product Name") ?? string(device, "kUSBProductString") ?? ""
      let match = MicModel.identifyUSB(vendor: MicModel.djiVendorID, product: product, name: name)
      guard match.isReceiver else { continue }

      let classes = interfaces(of: device)
      let issue: DeviceIssue? = {
        if let classified = classify(product: product, interfaces: classes) { return classified }
        if !classes.isEmpty && !classes.isSuperset(of: [1, 3]) { return .incomplete }
        return nil
      }()
      let health = InterfaceHealth(
        attached: true,
        productID: product,
        productName: name.isEmpty ? nil : name,
        detectedModel: match.model,
        usbAudio: classes.contains(1),
        hidButtons: classes.contains(3),
        djiControl: classes.contains(255),
        channelCompatible: product != quadProduct,
        issue: issue)
      if issue == nil { return health }
      fallback = fallback ?? health
    }
    return fallback ?? .empty
  }

  static func scan() -> DeviceIssue? {
    inspect().issue
  }

  private static func interfaces(of device: io_registry_entry_t) -> Set<Int> {
    var children: io_iterator_t = IO_OBJECT_NULL
    guard IORegistryEntryGetChildIterator(device, kIOServicePlane, &children) == KERN_SUCCESS
    else { return [] }
    defer { IOObjectRelease(children) }
    var classes: Set<Int> = []
    while case let child = IOIteratorNext(children), child != IO_OBJECT_NULL {
      defer { IOObjectRelease(child) }
      if IOObjectConformsTo(child, "IOUSBHostInterface") != 0,
        let value = number(child, "bInterfaceClass")
      {
        classes.insert(value)
      }
    }
    return classes
  }

  private static func number(_ entry: io_registry_entry_t, _ key: String) -> Int? {
    (IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?
      .takeRetainedValue() as? NSNumber)?.intValue
  }

  private static func string(_ entry: io_registry_entry_t, _ key: String) -> String? {
    IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?
      .takeRetainedValue() as? String
  }

  func title(_ l: AppLanguage) -> String {
    switch self {
    case .incomplete: l.text("接口不完整，请重新插拔", "Incomplete connection. Replug it.")
    case .quadChannel: l.text("请切回单声道或双声道", "Switch to mono or stereo")
    }
  }

  func advice(_ l: AppLanguage) -> String {
    switch self {
    case .incomplete:
      l.text(
        "接收器已连上，但没有提供麦克风或按键接口。请将接收器关机再开机，然后重新插入。仍未恢复时，换一根线或换一个接口。",
        "The receiver is connected but did not provide its microphone or button interface. Turn it off and on, then plug it in again. If that fails, try another cable or port."
      )
    case .quadChannel:
      l.text(
        "接收器处于四声道模式，按键无法使用。请在接收器上切回单声道或双声道。只用一个发射器时推荐单声道。",
        "The receiver is in four-channel mode, so its buttons are unavailable. Switch it to mono or stereo. Mono works best with one transmitter."
      )
    }
  }
}
