import SwiftUI

/// Values reported by the hardware. Reading them never sends a command.
nonisolated struct Telemetry: Equatable, Sendable {
  struct Battery: Equatable, Sendable {
    static let full = 6
    let bars: Int?
    let charging: Bool

    /// The device counts down: 1 is full, 7 is empty. Anything else is unknown.
    init(code: Int, charging: Bool) {
      bars = (1...7).contains(code) ? 7 - code : nil
      self.charging = charging
    }
    var low: Bool { !charging && (bars ?? Self.full) <= 1 }
  }

  struct Transmitter: Equatable, Sendable {
    let slot: Int
    let battery: Battery
    /// 0 off, 1 basic, 2 strong, otherwise unknown.
    let noise: Int
    let storage: Int?
  }

  let receiver: Battery
  let transmitters: [Transmitter]

  /// Call only from the bridge worker.
  static func read() -> Telemetry? {
    let rx = receiverStatus()
    guard rx.known != 0 else { return nil }
    return Telemetry(
      receiver: Battery(code: Int(rx.battery), charging: rx.charging != 0),
      transmitters: (1...4).compactMap { slot in
        let tx = transmitterStatus(Int32(slot))
        guard tx.known != 0 else { return nil }
        return Transmitter(
          slot: slot, battery: Battery(code: Int(tx.battery), charging: tx.charging != 0),
          noise: Int(tx.noise),
          storage: tx.total > 0 && tx.remaining >= 0
            ? min(100, Int(tx.remaining) * 100 / Int(tx.total)) : nil)
      })
  }

  static let sample = Telemetry(
    receiver: Battery(code: 2, charging: true),
    transmitters: [
      Transmitter(slot: 1, battery: Battery(code: 3, charging: false), noise: 1, storage: 97)
    ])
}

extension Telemetry.Battery {
  func text(_ l: AppLanguage) -> String {
    guard let bars else { return l.text("未知", "Unknown") }
    return "\(bars)/\(Self.full)" + (charging ? l.text(" 充电中", " charging") : "")
  }
}

extension Telemetry.Transmitter {
  func noiseText(_ l: AppLanguage) -> String {
    switch noise {
    case 0: l.text("关闭", "Off")
    case 1: l.text("基础", "Basic")
    case 2: l.text("强", "Strong")
    default: l.text("未知", "Unknown")
    }
  }
}

struct BatteryGauge: View {
  let title: String
  let battery: Telemetry.Battery
  let language: AppLanguage
  var showsTitle = true

  private var color: Color {
    battery.charging ? Studio.green : battery.low ? Studio.amber : Color(white: 0.86)
  }

  var body: some View {
    HStack(spacing: 6) {
      if showsTitle {
        Text(title).font(.system(size: 12)).foregroundStyle(Studio.silver)
      }
      HStack(spacing: 1.5) {
        ForEach(0..<Telemetry.Battery.full, id: \.self) { index in
          RoundedRectangle(cornerRadius: 0.8)
            .fill(index < (battery.bars ?? 0) ? color : Color(white: 0.27))
            .frame(width: 3, height: 8)
        }
      }
      .padding(2)
      .overlay(RoundedRectangle(cornerRadius: 3.5).stroke(Color(white: 0.45), lineWidth: 1))
      if battery.bars == nil {
        Text(verbatim: "?").font(.system(size: 11)).foregroundStyle(Studio.silver)
      } else if battery.charging {
        Image(systemName: "bolt.fill").font(.system(size: 9)).foregroundStyle(color)
      }
    }
    .fixedSize()
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(title + language.text("电量", " battery"))
    .accessibilityValue(battery.text(language))
    .help(title + language.text("电量 ", " battery ") + battery.text(language))
  }
}
