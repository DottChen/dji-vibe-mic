import Foundation
import RemoteCore

nonisolated enum AppLanguage: String, CaseIterable, Identifiable {
  case chinese = "zh-Hans"
  case english = "en"

  var id: String { rawValue }
  static let defaultsKey = "appLanguage"

  static func preferred(_ identifiers: [String] = Locale.preferredLanguages) -> Self {
    for identifier in identifiers {
      switch Locale.Language(identifier: identifier).languageCode?.identifier {
      case "zh": return .chinese
      case "en": return .english
      default: continue
      }
    }
    return .english
  }

  func text(_ zh: String, _ en: String) -> String {
    self == .chinese ? zh : en
  }
}

enum DeviceStatus: CaseIterable {
  case idle, preview, conflict, recordingShortcut, paused, disabled
  case waitingForReceiver, waitingForTransmitter, connecting, connected
  case inputMonitoring, multipleReceivers, unavailable, retrying
  case recording, unsafeSettings, full, wrongDevice, restoreFailed

  func text(in language: AppLanguage) -> String {
    switch self {
    case .idle: language.text("未启动", "Not started")
    case .preview: language.text("离线预览", "Offline preview")
    case .conflict: language.text("旧版运行中", "Previous version running")
    case .recordingShortcut: language.text("录制快捷键中", "Recording shortcut")
    case .paused: language.text("已暂停", "Paused")
    case .disabled: language.text("已关闭", "Off")
    case .waitingForReceiver: language.text("等待接收器", "Waiting for receiver")
    case .waitingForTransmitter: language.text("等待发射器", "Waiting for transmitter")
    case .connecting: language.text("连接中", "Connecting")
    case .connected: language.text("已连接", "Connected")
    case .inputMonitoring: language.text("需要输入监控权限", "Input Monitoring required")
    case .multipleReceivers: language.text("仅连接一个接收器", "Connect one receiver")
    case .unavailable: language.text("未识别，重试中", "Unrecognized, retrying")
    case .retrying: language.text("连接失败，重试中", "Retrying connection")
    case .recording: language.text("内录结束后重试", "Retrying after recording")
    case .unsafeSettings:
      language.text(
        "关闭循环、开机及低电量自动内录，开启按键内录和降噪",
        "Disable loop, startup and low-power recording. Enable the record and noise reduction buttons."
      )
    case .full: language.text("内录空间不足", "Recording storage full")
    case .wrongDevice: language.text("仅连接一个接收器和一个发射器", "Connect one receiver and one transmitter")
    case .restoreFailed:
      language.text("恢复失败，请检查内录和降噪", "Restore failed. Check recording and noise reduction.")
    }
  }
}

enum LastEvent {
  case none, needsAction, listening, paused, invalidShortcut, reset, previewOnly, saved
  case checkTransmitter, inputChanged, skipped
  case sent(Shortcut)

  func text(in language: AppLanguage) -> String {
    switch self {
    case .none: ""
    case .needsAction: language.text("请先启用按键", "Enable a button first")
    case .listening: language.text("等待按键", "Waiting for a press")
    case .paused: language.text("已暂停", "Paused")
    case .invalidShortcut: language.text("快捷键无效或已占用", "Invalid or duplicate shortcut")
    case .reset: language.text("已恢复默认快捷键", "Shortcuts reset")
    case .previewOnly: language.text("仅本次预览生效", "Preview only")
    case .saved: language.text("已保存", "Saved")
    case .checkTransmitter: language.text("请检查发射器后重试", "Check the transmitter before retrying")
    case .inputChanged: language.text("输入已变化，已跳过", "Skipped after input changed")
    case .skipped: language.text("按键未确认，已跳过", "Unconfirmed press skipped")
    case .sent(let key): language.text("已发送 ", "Sent ") + key.keycaps(in: language).joined()
    }
  }
}

extension TapAction {
  func title(_ language: AppLanguage) -> String {
    switch self {
    case .dictate: language.text("单击配对键", "Tap Link")
    case .send: language.text("单击电源键", "Tap Power")
    case .undo: language.text("双击电源键", "Double-tap Power")
    }
  }
}

extension Shortcut {
  /// Labels follow the assigned key, including when the user swaps gestures.
  func caption(_ language: AppLanguage) -> String {
    switch self {
    case .standard(.dictate): language.text("地球键", "Globe")
    case .standard(.send): language.text("回车", "Return")
    case .standard(.undo): language.text("撤销", "Undo")
    default: language.text("自定义", "Custom")
    }
  }
}
