import Foundation
import RemoteCore

/// The bridge has one owner. Each session gets a new generation and a frozen
/// binding set. Queued input cannot cross an edit, sleep or device reset.
final class PowerLoop {
  nonisolated enum Mode: Equatable, Sendable { case buttons, monitor }
  private let queue = DispatchQueue(label: "mic3.receiver.power", qos: .userInitiated)
  private var generation: UInt64 = 0
  private weak var model: AppModel?

  func stop() { generation &+= 1 }

  func drain(_ done: @escaping @MainActor () -> Void) {
    stop()
    queue.async { DispatchQueue.main.async { done() } }
  }

  func start(_ owner: AppModel, mode: Mode = .buttons) {
    stop()
    model = owner
    let ticket = generation
    let bindings = owner.bindings
    queue.async { [self] in run(ticket, bindings, mode: mode) }
  }

  nonisolated private func run(_ ticket: UInt64, _ bindings: Bindings, mode: Mode) {
    func valid() -> Bool { DispatchQueue.main.sync { generation == ticket } }
    func report(_ state: Int32) {
      DispatchQueue.main.sync {
        if generation == ticket { model?.updatePower(state) }
      }
    }

    var shown: Telemetry?
    func publish() {
      let latest = Telemetry.read()
      guard latest != shown else { return }
      shown = latest
      DispatchQueue.main.sync { if generation == ticket { model?.updateTelemetry(latest) } }
    }

    if mode == .monitor {
      while valid() {
        var state = connectMonitor()
        publish()
        while state == Ready && valid() {
          let event = pollMonitor()
          publish()
          if event != Waiting {
            state = event
            break
          }
        }
        disconnectMic()
        publish()
        for _ in 0..<8 {
          if !valid() { return }
          Thread.sleep(forTimeInterval: 0.2)
        }
      }
      return
    }

    while valid() {
      var state = connectMic()
      report(state)
      publish()
      while state == Ready && valid() {
        let event = nextPower()
        if event == Waiting {
          publish()
          continue
        }
        guard let action = PowerDecision.action(event) else {
          state = event
          break
        }
        let stamp = uptimeMS()
        let restore = DispatchQueue.main.sync {
          guard generation == ticket, bindings.enabled(action), let model else { return false }
          model.capture(action, at: stamp)
          return true
        }
        // An unbound edge belongs to the physical microphone. Start
        // with a fresh baseline instead of undoing its native action.
        guard restore else {
          state = Int32(Interrupted)
          break
        }

        let result = restoreMic()
        DispatchQueue.main.sync {
          if generation == ticket {
            model?.finish(action, at: stamp, result: result)
          } else if result == HardwareError {
            model?.updatePower(result)
          }
        }
        if result > Ready {
          state = result
          break
        }
      }
      disconnectMic()
      publish()
      report(state)
      if state == HardwareError { return }
      for _ in 0..<10 {
        if !valid() { return }
        Thread.sleep(forTimeInterval: 0.2)
      }
    }
  }
}

enum PowerDecision {
  nonisolated static func action(_ event: Int32) -> TapAction? {
    switch Int(event) {
    case ReturnKey: .send
    case UndoKey: .undo
    default: nil
    }
  }

  static func mayPost(result: Int32, elapsed: Int, active: Bool) -> Bool {
    active && result == Ready && (0..<650).contains(elapsed)
  }
}
