import SwiftUI

extension AppModel {
  /// High-level status summary used by tooltips, menu bar header, and status pills.
  var summary: (text: String, color: Color) {
    let l = language
    if recording { return (l.text("录入快捷键中", "Recording shortcut"), Studio.blue) }
    if preview { return (receiver, Studio.blue) }
    if conflict { return (l.text("请先退出旧版", "Quit the previous app first"), Studio.amber) }
    if powerState == .restoreFailed {
      return (l.text("请检查内录和降噪", "Check recording and noise reduction"), Studio.amber)
    }
    if let issue { return (issue.title(l), Studio.amber) }
    if !needsHID && !anyPower {
      return (l.text("请启用按键", "Enable a button first"), Studio.silver)
    }
    if !permitted { return (l.text("需要系统权限", "Permission required"), Studio.amber) }
    if !running { return (l.text("监听已暂停", "Paused"), Studio.silver) }
    if needsHID && !receiverConnected { return (receiver, Studio.amber) }
    if anyPower && hardwareModel.supportsPowerButtons && !powerConnected {
      switch powerState {
      case .unsafeSettings, .wrongDevice:
        return (l.text("请检查发射器设置", "Check transmitter settings"), Studio.amber)
      default: return (power, Studio.amber)
      }
    }
    return (l.text("已连接，正在监听", "Connected and listening"), Studio.green)
  }
}
