// Adapted from Misakago/dji-vibe-mic (MIT, © 2026 Misakago).
import Foundation

/// Supported DJI wireless microphone transmitter/receiver models.
public enum MicModel: String, CaseIterable, Codable, Identifiable, Sendable {
  case mic3 = "Mic3"
  case mini = "Mini"
  case mini2 = "Mini2"
  case mini2S = "Mini2S"
  case mic2 = "Mic2"
  case mic = "Mic"

  public static let djiVendorID = 0x2ca3
  public static let mic3StereoProductID = 0x4015
  public static let mic3QuadProductID = 0x4115
  public static let miniProductID = 0x4011

  public var id: String { rawValue }

  public var title: String {
    switch self {
    case .mic3: "DJI Mic 3"
    case .mini: "DJI Mic Mini"
    case .mini2: "DJI Mic Mini 2"
    case .mini2S: "DJI Mic Mini 2S"
    case .mic2: "DJI Mic 2"
    case .mic: "DJI Mic"
    }
  }

  public var shortTitle: String {
    switch self {
    case .mic3: "Mic 3"
    case .mini: "Mini"
    case .mini2: "Mini 2"
    case .mini2S: "Mini 2S"
    case .mic2: "Mic 2"
    case .mic: "Mic"
    }
  }

  /// Only DJI Mic 3 exposes the private USB control protocol for power-button capture and TX/RX telemetry.
  public var supportsPowerButtons: Bool { self == .mic3 }
  public var supportsTelemetry: Bool { self == .mic3 }

  /// Subdirectory name under Resources/Models/.
  public var assetDirectoryName: String { rawValue }

  public func assets(in base: URL) -> URL {
    base.appendingPathComponent(assetDirectoryName, isDirectory: true)
  }

  /// Camera orbit sign and cap travel distance for the Cycles-lit Practice mesh (from Misakago/dji-vibe-mic).
  public var lensAndTravel: SIMD2<Float> {
    self == .mini ? SIMD2(-1, 0.512) : SIMD2(1, -0.26)
  }

  private static let names: [String: Self] = [
    "dji-mic-mini": .mini, "dji-mic-mini2": .mini2, "dji-mic-mini2s": .mini2S,
    "dji-mic": .mic, "dji-mic2": .mic2, "dji-mic3": .mic3,
    "dji mic mini": .mini, "djimicmini": .mini,
    "dji mic mini 2": .mini2, "dji mic mini2": .mini2, "djimicmini2": .mini2,
    "dji mic mini 2s": .mini2S, "dji mic mini2s": .mini2S, "djimicmini2s": .mini2S,
    "dji mic": .mic, "djimic": .mic,
    "dji mic 2": .mic2, "dji mic2": .mic2, "djimic2": .mic2,
    "dji mic 3": .mic3, "dji mic3": .mic3, "djimic3": .mic3,
  ]

  public static func named(_ name: String) -> Self? {
    guard name.utf8.count <= 80 else { return nil }
    let label = name.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
    if let match = names[label] { return match }
    guard let split = label.lastIndex(where: { "(-_".contains($0) }) else { return nil }
    let prefix = label[..<split].trimmingCharacters(in: .whitespaces)
    guard let match = names[prefix] else { return nil }
    var id = label[label.index(after: split)...]
    if label[split] == "(" {
      guard id.last == ")" else { return nil }
      id = id.dropLast()
    }
    let code = id.trimmingCharacters(in: .whitespaces).utf8
    guard code.count == 6 || (prefix == "dji-mic2" && code.count == 4),
      code.allSatisfy({ (48...57).contains($0) || (97...122).contains($0) })
    else { return nil }
    return match
  }

  public static func receiverHint(_ name: String) -> Self? {
    let label = name.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
    for suffix in [" receiver", " rx", "_rx", "-rx"] where label.hasSuffix(suffix) {
      return named(String(label.dropLast(suffix.count)))
    }
    return named(label)
  }

  public static func receiverCandidate(_ name: String) -> Bool {
    let label = name.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
    return label == "wireless mic rx" || label == "wireless microphone rx"
      || label == "dji mic series mobile receiver"
      || receiverHint(label) != nil
  }

  /// Identifies a DJI USB receiver from vendor/product/name.
  /// Returns nil if this USB device is not a recognized DJI wireless mic receiver.
  public static func identifyUSB(vendor: Int, product: Int, name: String) -> (
    isReceiver: Bool, model: MicModel?
  ) {
    guard vendor == djiVendorID, (1...0xffff).contains(product) else { return (false, nil) }
    let knownProduct =
      product == mic3StereoProductID || product == mic3QuadProductID || product == miniProductID
    guard knownProduct || receiverCandidate(name) else { return (false, nil) }
    if let hinted = receiverHint(name) {
      return (true, hinted)
    }
    if product == mic3StereoProductID || product == mic3QuadProductID {
      return (true, .mic3)
    }
    if product == miniProductID {
      return (true, .mini)
    }
    return (true, nil)
  }
}
