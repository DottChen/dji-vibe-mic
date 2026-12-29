import SwiftUI
import RemoteCore

struct SettingsView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            deviceStatus.padding(.top, 16)
            shortcuts.padding(.top, 16)
            Spacer(minLength: 8)
            powerNote
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 18)
        .frame(width: 560, height: 580)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "mic.fill")
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .frame(width: 42, height: 42)
                .background(Color.accentColor.opacity(0.12), in: .rect(cornerRadius: 12))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("Vibe Mic 3").font(.title2.weight(.semibold))
                Group {
                    if model.conflict {
                        Label("请先退出旧版监听程序，再点「重新检查」。", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    } else if model.preview {
                        Text("离线预览，不连接设备，改动仅本次有效。").foregroundStyle(.secondary)
                    } else if model.recording {
                        Text("录入快捷键期间暂停监听").foregroundStyle(.secondary)
                    } else {
                        HStack(spacing: 6) {
                            Circle().fill(model.running ? Color.green : Color.secondary).frame(width: 7, height: 7)
                            Text(model.running ? "正在监听按键" : "监听已暂停").foregroundStyle(.secondary)
                        }
                    }
                }
                .font(.callout)
            }
            Spacer(minLength: 4)
            Button(model.running ? "暂停监听" : "开始监听") { model.toggle() }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(model.preview || model.recording || (model.conflict && !model.running))
        }
        .frame(height: 46)
    }

    private var deviceStatus: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                status("USB 接收器", value: model.receiver)
                Button("重新检查") { model.refresh() }
                    .disabled(model.preview || model.recording)
            }
            .frame(height: 40)
            Divider()
            status("电源键", value: model.power).frame(minHeight: 42)
            Divider()
            HStack(spacing: 12) {
                Text("系统权限").frame(width: 78, alignment: .leading)
                if model.preview {
                    Text("预览时不检查权限").foregroundStyle(.secondary)
                    Spacer()
                } else {
                    permission("辅助功能", granted: model.trusted)
                    if model.bindings.enabled(.dictate) {
                        permission("输入监控", granted: model.monitored)
                    }
                    Spacer(minLength: 0)
                    if !model.trusted || (model.bindings.enabled(.dictate) && !model.monitored) {
                        Button("允许访问…") { model.requestAccess() }
                            .disabled(model.conflict || model.recording)
                    }
                }
            }
            .frame(height: 40)
            Divider()
            status("最近操作", value: model.lastEvent).frame(minHeight: 38)
        }
        .panel()
    }

    private func status(_ title: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title).frame(width: 78, alignment: .leading)
            Text(value.isEmpty ? "暂无" : value)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(value)
        }
    }

    private func permission(_ title: String, granted: Bool) -> some View {
        HStack(spacing: 5) {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.circle")
                .foregroundStyle(granted ? Color.green : Color.orange)
            Text(title)
        }
        .font(.callout)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(granted ? "已允许" : "未允许")
    }

    private var shortcuts: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("快捷键").font(.headline)
                Spacer()
                Button("恢复默认快捷键") { model.reset() }
                    .buttonStyle(.link)
                    .disabled(model.recording)
            }
            .frame(height: 22)
            VStack(spacing: 0) {
                ForEach(TapAction.allCases, id: \.self) { action in
                    if action != .dictate { Divider() }
                    shortcutRow(action)
                }
            }
            .panel()
            Text(model.recording ? "按下新的快捷键，或按 Esc 取消。" : "所有应用共用这组快捷键。在聊天窗口中，回车可能直接发送消息。")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private func shortcutRow(_ action: TapAction) -> some View {
        let title = switch action {
        case .dictate: "配对键单击"
        case .send: "电源键单击"
        case .undo: "电源键双击"
        }
        let enabled = model.bindings.enabled(action)
        return HStack(spacing: 12) {
            Image(systemName: action == .dictate ? "link" : "power")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 18)
                .accessibilityHidden(true)
            Text(title)
            Spacer(minLength: 4)
            ShortcutRecorder(
                shortcut: model.bindings[action],
                onChange: { model.assign($0, to: action) },
                onRecording: { model.setRecording($0) }
            )
            .frame(width: 156, height: 28)
            Toggle(title, isOn: Binding(
                get: { model.bindings.enabled(action) },
                set: { model.setEnabled($0, for: action) }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
            .fixedSize()
            .disabled(model.recording)
            .help(enabled ? "停用\(title)" : "启用\(title)")
        }
        .frame(height: 48)
    }

    private var powerNote: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "info.circle").foregroundStyle(.secondary).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("需要正常内录时，请先暂停监听。").fontWeight(.medium)
                Text("电源键单击会启动内录，应用会尝试停录，可能留下短录音。双击后会尝试恢复原来的降噪设置。应用根据状态变化判断按键，在接收器屏幕上操作也可能触发快捷键。")
                    .foregroundStyle(.secondary)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.callout)
    }
}

private extension View {
    func panel() -> some View {
        padding(.horizontal, 14)
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.62), in: .rect(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(.quaternary) }
    }
}
