import SwiftUI

extension AppModel {
  /// A connected receiver does not by itself prove that a transmitter is ready.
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
    if anyPower && !powerConnected {
      switch powerState {
      case .unsafeSettings, .wrongDevice:
        return (l.text("请检查发射器设置", "Check transmitter settings"), Studio.amber)
      default: return (power, Studio.amber)
      }
    }
    return (l.text("已连接，正在监听", "Connected and listening"), Studio.green)
  }
}

struct DeviceDetails: View {
  @ObservedObject var model: AppModel
  private var lang: AppLanguage { model.language }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        Text(lang.text("设备与权限", "Device and access")).font(.headline)
        Spacer()
        if !model.preview {
          Button(lang.text("重新检查", "Check again")) { model.refresh() }
            .disabled(model.recording)
        }
      }
      if model.preview {
        Text(
          lang.text(
            "离线演示不连接设备，不发快捷键，设置仅本次生效。",
            "Preview stays offline. No keys are sent or settings saved."))
      } else if model.conflict {
        Text(
          lang.text(
            "请退出其他 Mic 监听程序，再重新检查。",
            "Quit other Mic listeners, then check again."))
      } else {
        line(lang.text("USB 接收器", "USB receiver"), model.receiver)
        line(lang.text("电源键", "Power button"), model.power)
        if let issue = model.issue {
          Text(issue.advice(lang)).font(.callout).foregroundStyle(Studio.amber)
        }
        Divider()
        permission(
          lang.text("辅助功能", "Accessibility"), granted: model.trusted,
          action: { model.requestAccessibility() })
        if model.needsHID {
          permission(
            lang.text("输入监控", "Input Monitoring"), granted: model.monitored,
            action: { model.requestInputMonitoring() })
        }
      }
      if model.telemetry != nil || (!model.preview && !model.conflict) {
        Divider()
        levels
      }
      if !model.preview {
        Divider()
        automation
      }
      if !model.lastEvent.isEmpty {
        line(lang.text("最近操作", "Last action"), model.lastEvent)
      }
      Divider()
      VStack(alignment: .leading, spacing: 8) {
        Text(
          lang.text(
            "快捷键在所有应用生效，回车可能直接发送消息。",
            "Shortcuts work across apps. Return can send a message."))
        if model.anyPower {
          Text(
            lang.text(
              "内录前先暂停监听。单击电源键会开始内录，应用会尝试停录，可能留下短录音。双击后会尝试还原降噪。接收器上的操作也可能触发快捷键。",
              "Pause before recording. Tapping Power starts recording. The app tries to stop it and may leave a short clip. After a double-tap it tries to restore noise reduction. Changes on the receiver can also trigger shortcuts."
            ))
        }
      }
      .font(.callout)
      .foregroundStyle(.secondary)
    }
    .fixedSize(horizontal: false, vertical: true)
    .padding(20)
    .frame(width: 364)
    .environment(\.colorScheme, .dark)
  }

  @ViewBuilder private var levels: some View {
    if let telemetry = model.telemetry {
      ForEach(telemetry.transmitters, id: \.slot) { tx in
        gauge(lang.text("发射器", "Transmitter"), tx.battery)
        line(lang.text("降噪", "Noise reduction"), tx.noiseText(lang))
        if let storage = tx.storage {
          line(lang.text("剩余内录空间", "Storage left"), "\(storage)%")
        }
      }
      gauge(lang.text("接收器", "Receiver"), telemetry.receiver)
    } else {
      line(
        lang.text("电量", "Battery"),
        !model.anyPower
          ? lang.text("启用任一电源键后显示", "Shown when a Power shortcut is on")
          : model.running
            ? lang.text("等待设备数据", "Waiting for the device")
            : lang.text("开始监听后显示", "Shown while listening"))
    }
  }

  private func gauge(_ title: String, _ battery: Telemetry.Battery) -> some View {
    HStack(spacing: 12) {
      Text(title).frame(width: 104, alignment: .leading)
      BatteryGauge(title: title, battery: battery, language: lang, showsTitle: false)
      Text(battery.text(lang)).foregroundStyle(.secondary)
    }
  }

  private var automation: some View {
    VStack(alignment: .leading, spacing: 8) {
      Toggle(
        LoginItem.title(lang),
        isOn: Binding(
          get: { LoginItem.status == .enabled },
          set: { _ in
            LoginItem.toggle(lang)
            model.objectWillChange.send()
          }))
      Toggle(
        lang.text("启动后自动开始监听", "Start Listening on Launch"),
        isOn: Binding(get: { model.listensOnLaunch }, set: { model.setListensOnLaunch($0) }))
      Toggle(
        lang.text("接入接收器时设为系统麦克风", "Use Receiver as Mic When Connected"),
        isOn: Binding(get: { model.selectsMic }, set: { model.setSelectsMic($0) }))
    }
    .toggleStyle(.checkbox)
  }

  private func line(_ title: String, _ value: String) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 12) {
      Text(title).frame(width: 104, alignment: .leading)
      Text(value).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
  }

  private func permission(_ title: String, granted: Bool, action: @escaping () -> Void) -> some View
  {
    HStack(spacing: 8) {
      Text(title)
      Spacer()
      Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.circle")
        .foregroundStyle(granted ? Studio.green : Studio.amber)
        .accessibilityLabel(
          granted ? lang.text("已允许", "Allowed") : lang.text("未允许", "Not allowed"))
      if !granted {
        Button(lang.text("允许访问…", "Allow access…"), action: action)
          .controlSize(.small)
          .disabled(model.recording)
      }
    }
  }
}
