import AppKit
import RemoteCore
import SwiftUI

/// Unified single-window VibeMic interface (`900 × 608`) with native sidebar navigation.
struct SettingsView: View {
  @ObservedObject var model: AppModel
  @ObservedObject var journal: DailyJournal
  @StateObject private var feedback: ButtonPreview
  let onCheckForUpdates: () -> Void
  @Environment(\.accessibilityReduceMotion) private var reduced

  init(
    model: AppModel,
    feedback: ButtonPreview = ButtonPreview(),
    onCheckForUpdates: @escaping () -> Void = {}
  ) {
    self.model = model
    self.journal = model.dailyJournal
    self.onCheckForUpdates = onCheckForUpdates
    _feedback = StateObject(wrappedValue: feedback)
  }

  private var lang: AppLanguage { model.language }

  var body: some View {
    HStack(spacing: 0) {
      sidebar
      Rectangle().fill(Studio.sidebarRule).frame(width: 1)
      detailPane
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Studio.panel)
    }
    .frame(width: Studio.size.width, height: Studio.size.height)
    .background(Studio.panel)
    .foregroundStyle(Studio.white)
    .preferredColorScheme(.dark)
    .environment(\.colorScheme, .dark)
    .onChange(of: model.hardwarePressed) {
      feedback.livePressed = model.hardwarePressed
    }
    .onChange(of: model.triggerCount) {
      guard let action = model.lastTrigger else { return }
      feedback.play([action], reduced: reduced)
    }
    .onChange(of: model.bindings) { feedback.stop() }
    .onChange(of: model.recording) { feedback.stop() }
    .onDisappear {
      feedback.livePressed = nil
      feedback.stop()
      feedback.interruptRotation()
    }
  }

  // MARK: - Sidebar (212pt)

  private var sidebar: some View {
    VStack(alignment: .leading, spacing: 0) {
      // Brand row below traffic lights
      HStack(spacing: 8) {
        ZStack {
          RoundedRectangle(cornerRadius: Studio.Radius.tile, style: .continuous)
            .fill(Color(red: 0.173, green: 0.176, blue: 0.204))
            .overlay(
              RoundedRectangle(cornerRadius: Studio.Radius.tile, style: .continuous)
                .strokeBorder(Color(red: 0.243, green: 0.251, blue: 0.290), lineWidth: 1))
          TablerIcon(glyph: .waveform, size: 15, strokeWidth: 2.0)
            .foregroundStyle(Studio.white)
        }
        .frame(width: 28, height: 28)

        Text(verbatim: "VibeMic")
          .font(.system(size: 14.5, weight: .semibold))
          .foregroundStyle(Studio.white)

        Spacer()

        SidebarStatusDot(
          color: brandDotStatus.color,
          size: 8,
          title: brandDotStatus.title,
          detail: brandDotStatus.detail)
          .padding(.trailing, -4)
      }
      .padding(.horizontal, 16)
      .padding(.top, 48)
      .padding(.bottom, 20)

      // Section 1: Core
      sidebarGroupTitle(lang.text("核心功能", "Core"))
      VStack(spacing: 4) {
        sidebarRow(.shortcuts, glyph: .command, tileColor: Studio.accent)
        sidebarRow(.daily, glyph: .waveform, tileColor: Studio.red)
        sidebarRow(.ai, glyph: .sparkles, tileColor: Studio.indigo)
      }
      .padding(.horizontal, 12)

      // Section 2: Device & System
      sidebarGroupTitle(lang.text("设备与系统", "Device & System"))
        .padding(.top, 20)
      VStack(spacing: 4) {
        sidebarRow(.device, glyph: .microphone, tileColor: Color(red: 0.176, green: 0.659, blue: 0.384))
        sidebarRow(.general, glyph: .settings, tileColor: Studio.slate)
      }
      .padding(.horizontal, 12)

      Spacer(minLength: 12)

      // Sticky Bottom Hardware Card (Concentric: Window 20 -> pad 8 -> Footer 12 -> pad 4 -> Button 8)
      sidebarFooterCard
        .padding(8)
    }
    .frame(width: Studio.sidebarWidth)
    .frame(maxHeight: .infinity)
    .background(Studio.sidebar)
  }

  private func sidebarGroupTitle(_ title: String) -> some View {
    Text(title)
      .font(.system(size: 10.5, weight: .semibold))
      .foregroundStyle(Studio.tertiary)
      .padding(.horizontal, 16)
      .padding(.bottom, 8)
  }

  private func sidebarRow(_ tab: SidebarTab, glyph: TablerGlyph, tileColor: Color) -> some View {
    let active = model.selectedTab == tab
    return Button {
      // Zero animation on sidebar navigation per emil-design-engineering (frequent daily action).
      model.selectedTab = tab
    } label: {
      HStack(spacing: 8) {
        ZStack {
          RoundedRectangle(cornerRadius: Studio.Radius.icon, style: .continuous)
            .fill(active ? Color.white.opacity(0.18) : tileColor)
          TablerIcon(glyph: glyph, size: 12.5, strokeWidth: 2.0)
            .foregroundStyle(Studio.white)
        }
        .frame(width: 20, height: 20)

        // Constant .medium weight across states prevents layout shift (ui-polish #2).
        Text(tab.title(lang))
          .font(.system(size: 13, weight: .medium))
          .foregroundStyle(active ? Studio.white : Color(red: 0.831, green: 0.843, blue: 0.875))
          .lineLimit(1)

        Spacer(minLength: 4)

        sidebarBadge(for: tab, active: active)
      }
      .padding(.horizontal, 4)
      .frame(height: 32)
      .background(
        active ? Studio.accent : Color.clear,
        in: RoundedRectangle(cornerRadius: Studio.Radius.nav, style: .continuous))
      .contentShape(RoundedRectangle(cornerRadius: Studio.Radius.nav, style: .continuous))
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier("nav." + tab.rawValue)
    .accessibilityAddTraits(active ? .isSelected : [])
  }

  private var brandDotStatus: (color: Color, title: String, detail: String?) {
    if model.conflict {
      return (
        Studio.amber,
        lang.text("按键监听已暂停", "Listening Paused"),
        lang.text("检测到旧版正在运行，请先退出旧版后重试", "A legacy instance is running; quit it first"))
    }
    if let issue = model.issue {
      return (Studio.amber, issue.title(lang), issue.advice(lang))
    }
    if model.running || model.preview {
      let detail: String = {
        if model.preview {
          return lang.text("接收器与发射器已连接", "Receiver and transmitter connected")
        }
        if model.receiverConnected && model.transmitterConnected {
          return lang.text("接收器与发射器已连接", "Receiver and transmitter connected")
        }
        if model.receiverConnected {
          return lang.text("接收器已连接 · 等待发射器", "Receiver connected · waiting for TX")
        }
        return model.receiver
      }()
      return (Studio.green, lang.text("按键监听中", "Button Listening Active"), detail)
    }
    return (
      Studio.tertiary,
      lang.text("按键监听已暂停", "Button Listening Paused"),
      lang.text("点击左下角「开始监听」启用麦克风按键", "Click Start Listening below to enable mic buttons"))
  }

  private var missingPermissionsSummary: String {
    if model.preview {
      return lang.text("缺少权限：麦克风", "Missing: Microphone")
    }
    var missing: [String] = []
    if !model.trusted { missing.append(lang.text("辅助功能", "Accessibility")) }
    if model.needsHID && !model.monitored { missing.append(lang.text("输入监控", "Input Monitoring")) }
    if journal.config.enabled && !journal.micAuthorized {
      missing.append(lang.text("麦克风", "Microphone"))
    }
    if journal.config.enabled && journal.config.captureSystemAudio
      && journal.systemAudioError != nil
    {
      missing.append(lang.text("系统音频录制", "System Audio"))
    }
    let sep = lang == .chinese ? "、" : ", "
    return lang.text("缺少权限：", "Missing: ") + missing.joined(separator: sep)
  }

  @ViewBuilder
  private func sidebarBadge(for tab: SidebarTab, active: Bool) -> some View {
    switch tab {
    case .device:
      if let issue = model.issue {
        SidebarStatusDot(
          color: active ? Studio.white : Studio.amber,
          size: 7,
          toneColor: Studio.amber,
          title: issue.title(lang),
          detail: issue.advice(lang))
      }
    case .general:
      if model.hasPermissionWarning || model.preview {
        SidebarStatusDot(
          color: active ? Studio.white : Studio.amber,
          size: 7,
          toneColor: Studio.amber,
          title: lang.text("需要系统权限", "Permissions Needed"),
          detail: missingPermissionsSummary)
      }
    default:
      EmptyView()
    }
  }

  private var weakestTransmitter: Telemetry.Transmitter? {
    model.telemetry?.transmitters.min(by: { ($0.battery.bars ?? 7) < ($1.battery.bars ?? 7) })
  }

  private var sidebarFooterCard: some View {
    VStack(spacing: 0) {
      Group {
        if model.displayedModel.supportsTelemetry, let telemetry = model.telemetry {
          HStack(spacing: 0) {
            if let tx = weakestTransmitter {
              BatteryGauge(title: "TX", battery: tx.battery, language: lang)
            } else {
              Text(verbatim: "TX —")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(Studio.tertiary)
            }
            Spacer(minLength: 4)
            BatteryGauge(title: "RX", battery: telemetry.receiver, language: lang)
          }
          .padding(.horizontal, 12)
        } else {
          HStack(spacing: 8) {
            Circle()
              .fill(
                model.interfaceHealth.attached || model.preview ? Studio.green : Studio.tertiary)
              .frame(width: 7, height: 7)
            Text(verbatim: model.displayedModel.title)
              .font(.system(size: 11.5, weight: .medium))
              .foregroundStyle(Studio.white)
              .lineLimit(1)
            Spacer(minLength: 0)
          }
          .padding(.horizontal, 12)
        }
      }
      .frame(height: 36)

      Rectangle()
        .fill(Color(red: 0.208, green: 0.216, blue: 0.255))
        .frame(height: 1)
        .padding(.horizontal, 4)

      Button(action: footerPrimaryAction) {
        HStack(spacing: 4) {
          TablerIcon(
            glyph: (model.running || model.preview) ? .playerPause : .playerPlay,
            size: 12, strokeWidth: 2.0)
          Text(footerButtonTitle)
        }
      }
      .buttonStyle(VibeButtonStyle(prominent: !model.running && !model.preview && model.permitted, height: 28, fillWidth: true))
      .disabled(model.recording || (!model.anyPower && !model.needsHID && !model.conflict))
      .padding(4)
      .accessibilityIdentifier("controls.primary")
    }
    .background(
      Color(red: 0.157, green: 0.161, blue: 0.188),
      in: RoundedRectangle(cornerRadius: Studio.Radius.footer, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: Studio.Radius.footer, style: .continuous)
        .strokeBorder(Color(red: 0.212, green: 0.220, blue: 0.259), lineWidth: 1))
  }

  private var footerButtonTitle: String {
    if model.conflict { return lang.text("重新检查", "Check Again") }
    if model.running || model.preview { return lang.text("暂停监听", "Pause") }
    if !model.permitted { return lang.text("允许访问…", "Allow Access…") }
    return lang.text("开始监听", "Start Listening")
  }

  private func footerPrimaryAction() {
    if model.preview {
      feedback.demonstrating
        ? feedback.stop()
        : feedback.play(TapAction.allCases.filter(model.bindings.enabled), demo: true, reduced: reduced)
    } else if model.conflict {
      model.refresh()
      model.selectedTab = .general
    } else if !model.running && !model.permitted {
      model.selectedTab = .general
      model.requestAccess()
    } else {
      model.toggle()
    }
  }

  // MARK: - Detail Switcher

  @ViewBuilder
  private var detailPane: some View {
    switch model.selectedTab {
    case .shortcuts:
      ShortcutsPane(model: model, feedback: feedback)
    case .daily:
      DailyJournalPane(model: model, journal: journal)
    case .ai:
      AIPane(model: model, journal: journal)
    case .device:
      DeviceAudioPane(model: model)
    case .general:
      GeneralPane(model: model, journal: journal, onCheckForUpdates: onCheckForUpdates)
    }
  }
}

// =========================================================================
// TAB 1: Shortcuts Pane (Artboard 01 & 07)
// =========================================================================

private struct ShortcutsPane: View {
  @ObservedObject var model: AppModel
  @ObservedObject var feedback: ButtonPreview
  @Environment(\.accessibilityReduceMotion) private var reduced

  private var lang: AppLanguage { model.language }
  private var powerSupported: Bool { model.displayedModel.supportsPowerButtons }
  private var enabledActions: [TapAction] {
    TapAction.allCases.filter { action in
      model.bindings.enabled(action) && (action == .dictate || powerSupported)
    }
  }

  var body: some View {
    VStack(spacing: 0) {
      PaneHeader(lang.text("按键控制", "Shortcuts")) {
        Button {
          model.reset()
        } label: {
          HStack(spacing: 4) {
            TablerIcon(glyph: .rotateCcw, size: 13)
            Text(lang.text("恢复默认", "Reset"))
          }
        }
        .buttonStyle(VibeButtonStyle(height: 28))
        .disabled(model.recording)
        .accessibilityIdentifier("shortcuts.reset")

        Button {
          if feedback.demonstrating {
            feedback.stop()
          } else {
            feedback.play(enabledActions.isEmpty ? [.dictate] : enabledActions, demo: true, reduced: reduced)
          }
        } label: {
          HStack(spacing: 4) {
            TablerIcon(glyph: feedback.demonstrating ? .playerStop : .playerPlay, size: 12)
            Text(
              feedback.demonstrating
                ? lang.text("停止演示", "Stop")
                : lang.text("按键演示", "Demo"))
          }
        }
        .buttonStyle(VibeButtonStyle(height: 28))
        .disabled(model.recording)
      }

      VStack(alignment: .leading, spacing: 0) {
        // Top taller wide 3D Hardware Model Showcase
        HardwareModelStage(model: model, feedback: feedback)
          .frame(height: 240)

        // Bottom Group 1: Link Button
        SectionHeading(title: lang.text("配对键", "Link Button"))
          .padding(.top, 16)
          .padding(.bottom, Studio.sectionHeaderGap)
        GroupedCard {
          shortcutRow(.dictate, disabled: false, showsDivider: false)
        }

        // Bottom Group 2: Power Button
        SectionHeading(
          title: lang.text("电源键", "Power Button"),
          trailing: powerSupported ? nil : lang.text("仅支持 DJI Mic 3", "DJI Mic 3 only")
        )
        .padding(.top, 16)
        .padding(.bottom, Studio.sectionHeaderGap)

        GroupedCard {
          shortcutRow(.send, disabled: !powerSupported, showsDivider: true)
          shortcutRow(.undo, disabled: !powerSupported, showsDivider: false)
        }

        // Contextual Notice Banner paired below Power Button (R = 14)
        noticeStrip
          .padding(.top, 12)
      }
      .padding(.horizontal, Studio.contentPadding)
      .padding(.vertical, Studio.paneVerticalPadding)

      Spacer(minLength: 0)
    }
  }

  private func shortcutRow(_ action: TapAction, disabled: Bool, showsDivider: Bool) -> some View {
    let title = action.title(lang)
    let key = model.bindings[action]
    let on = model.bindings.enabled(action) && !disabled
    let lit = !disabled && feedback.highlight == action

    return VStack(spacing: 0) {
      HStack(spacing: 8) {
        Button {
          guard !disabled else { return }
          feedback.play([action], reduced: reduced)
        } label: {
          HStack(spacing: 0) {
            Text(title)
              .font(.system(size: 13, weight: .medium))
              .foregroundStyle(disabled ? Studio.disabled : (lit ? Studio.blue : Studio.white))
              .lineLimit(1)
              .minimumScaleFactor(0.92)
            Spacer(minLength: 0)
          }
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled || model.recording)
        .accessibilityIdentifier("preview." + action.rawValue)

        ShortcutRecorder(
          shortcut: key,
          language: lang,
          lit: lit,
          onChange: { model.assign($0, to: action) },
          onRecording: { model.setRecording($0) }
        )
        .frame(width: 204, height: 30)
        .padding(.trailing, 12)
        .disabled(disabled)
        .accessibilityIdentifier("shortcut." + action.rawValue)

        Toggle(
          title,
          isOn: Binding(
            get: { on },
            set: { model.setEnabled($0, for: action) })
        )
        .toggleStyle(.switch)
        .labelsHidden()
        .controlSize(.small)
        .disabled(disabled || model.recording)
        .accessibilityIdentifier("enabled." + action.rawValue)
      }
      .padding(.horizontal, Studio.cardPadding)
      .frame(height: Studio.rowHeightSingle)
      .onHover { inside in
        guard !disabled else { return }
        if inside {
          feedback.hover = action
        } else if feedback.hover == action {
          feedback.hover = nil
        }
      }

      if showsDivider {
        FormDivider()
      }
    }
  }

  private var noticeStrip: some View {
    let isWarn = powerSupported
    return HStack(spacing: 8) {
      TablerIcon(glyph: .infoCircle, size: 16, strokeWidth: 1.8)
        .foregroundStyle(isWarn ? Studio.amber : Studio.secondary)
      Text(
        isWarn
          ? lang.text("内录前请暂停监听", "Pause listening before internal recording")
          : lang.text("非 Mic 3 机型支持配对键与音频录音", "Link button and audio recording supported on this model")
      )
      .font(.system(size: 12, weight: .medium))
      .foregroundStyle(isWarn ? Studio.amberText : Studio.secondary)
      .lineLimit(1)
      Spacer(minLength: 0)
    }
    .padding(.horizontal, Studio.cardPadding)
    .frame(height: 40)
    .background(
      isWarn ? Studio.amberSoft : Color(red: 0.133, green: 0.137, blue: 0.161),
      in: RoundedRectangle(cornerRadius: Studio.Radius.card, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: Studio.Radius.card, style: .continuous)
        .strokeBorder(isWarn ? Studio.amberBorder : Studio.groupBorder, lineWidth: 1))
  }
}

// =========================================================================
// TAB 3: Transcription & AI Pane (Artboard 03)
// =========================================================================

private struct AIPane: View {
  @ObservedObject var model: AppModel
  @ObservedObject var journal: DailyJournal

  private enum KeyVerifyState: Equatable {
    case idle
    case verifying
    case verified
    case failed(short: String, detail: String)
  }

  @State private var openAIKey = ""
  @State private var anthropicKey = ""
  @State private var geminiKey = ""
  @State private var doubaoKey = ""
  @State private var keyStates: [SecretAccount: KeyVerifyState] = [:]
  @State private var newVoiceprintName = ""
  @State private var renamingProfileID: String?
  @State private var renameDraft = ""

  private var lang: AppLanguage { model.language }
  private var cfg: DailyConfig { journal.config }

  var body: some View {
    VStack(spacing: 0) {
      PaneHeader(lang.text("转录与总结", "Transcription & Summary"))

      ScrollView {
        VStack(alignment: .leading, spacing: Studio.sectionGap) {
          transcriptionSection
          voiceprintSection
          summarySection
          apiKeysSection
        }
        .padding(.horizontal, Studio.contentPadding)
        .padding(.vertical, Studio.paneVerticalPadding)
      }
    }
    .onAppear {
      loadSecrets()
      model.refreshCLIStatus()
      journal.refreshVoiceprintProfiles()
    }
    .onDisappear {
      if journal.isRecordingVoiceprint {
        journal.cancelVoiceprintRecording()
      }
    }
  }

  private var transcriptionSection: some View {
    VStack(alignment: .leading, spacing: Studio.sectionHeaderGap) {
      SectionHeading(title: lang.text("语音转录", "Transcription"))
      GroupedCard {
        FormRow(title: lang.text("引擎", "Engine"), showsDivider: true) {
          FitMenuPicker(
            options: TranscriptionProvider.allCases,
            selection: cfg.transcriptionProvider,
            title: { $0.title(lang) },
            onSelect: { val in journal.updateConfig { $0.transcriptionProvider = val } })
        }

        if cfg.transcriptionProvider == .doubao {
          FormRow(title: lang.text("模型", "Model"), showsDivider: true) {
            FitMenuPicker(
              options: DoubaoTranscriptionModel.allCases,
              selection: cfg.transcriptionDoubaoModel,
              title: { $0.title(lang) },
              onSelect: { val in journal.updateConfig { $0.transcriptionDoubaoModel = val } })
          }
        } else if cfg.transcriptionProvider == .gemini {
          FormRow(title: lang.text("模型", "Model"), showsDivider: true) {
            FitMenuPicker(
              options: GeminiTranscriptionModel.allCases,
              selection: cfg.transcriptionGeminiModel,
              title: { $0.title(lang) },
              onSelect: { val in journal.updateConfig { $0.transcriptionGeminiModel = val } })
          }
        } else if cfg.transcriptionProvider == .openAI {
          FormRow(title: lang.text("模型", "Model"), showsDivider: true) {
            FitMenuPicker(
              options: OpenAITranscriptionModel.allCases,
              selection: cfg.transcriptionOpenAIModel,
              title: { $0.title(lang) },
              onSelect: { val in journal.updateConfig { $0.transcriptionOpenAIModel = val } })
          }
        }

        FormRow(title: lang.text("语言", "Language"), showsDivider: true) {
          FitMenuPicker(
            options: TranscriptionLocale.allCases,
            selection: cfg.transcriptionLocale,
            title: { $0.title(lang) },
            onSelect: { val in journal.updateConfig { $0.transcriptionLocale = val } })
        }

        FormRow(
          title: lang.text("说话人识别", "Speaker Diarization"),
          subtitle: lang.text(
            "自动区分对话中的不同发言人并在时间线与总结中标注",
            "Distinguish multiple speakers in the timeline and summary"),
          showsDivider: false
        ) {
          diarizationSupportNote
          Toggle(
            lang.text("说话人识别", "Speaker Diarization"),
            isOn: Binding(
              get: { cfg.enableSpeakerDiarization },
              set: { val in
                journal.updateConfig { $0.enableSpeakerDiarization = val }
                if val && usesLocalAsyncDiarizer {
                  journal.downloadDiarizerModels()
                }
              })
          )
          .toggleStyle(.switch)
          .labelsHidden()
          .controlSize(.small)
        }
      }
    }
  }

  private var usesLocalAsyncDiarizer: Bool {
    switch cfg.transcriptionProvider {
    case .gemini: false
    case .openAI: cfg.transcriptionOpenAIModel != .gpt4oTranscribeDiarize
    case .appleOffline, .doubao: true
    }
  }

  @ViewBuilder
  private var diarizationSupportNote: some View {
    if usesLocalAsyncDiarizer {
      switch journal.diarizerModelState {
      case .ready:
        EmptyView()
      case .downloading(let pct):
        HStack(spacing: 8) {
          ProgressView()
            .controlSize(.mini)
            .scaleEffect(0.75)
          Text(
            lang.text(
              "正在准备 \(Int((pct * 100).rounded()))%",
              "Preparing \(Int((pct * 100).rounded()))%")
          )
          .font(.system(size: 11))
          .monospacedDigit()
          .foregroundStyle(Studio.blue)
        }
      case .failed:
        HStack(spacing: 8) {
          Text(lang.text("准备失败", "Setup failed"))
            .font(.system(size: 11))
            .foregroundStyle(Studio.amberText)
          Button(lang.text("重试", "Retry")) {
            journal.downloadDiarizerModels()
          }
          .buttonStyle(VibeButtonStyle(height: 22))
        }
      case .notDownloaded:
        if cfg.enableSpeakerDiarization {
          Button(lang.text("下载模型", "Download")) {
            journal.downloadDiarizerModels()
          }
          .buttonStyle(VibeButtonStyle(height: 22))
        }
      }
    }
  }

  private var voiceprintSection: some View {
    let profiles = journal.voiceprintProfiles
    return VStack(alignment: .leading, spacing: Studio.sectionHeaderGap) {
      HStack(alignment: .firstTextBaseline) {
        Text(lang.text("说话人声纹", "Speaker Voiceprints"))
          .font(.system(size: 12, weight: .semibold))
          .foregroundStyle(Studio.secondary)
        Spacer()
        if profiles.isEmpty {
          Text(
            lang.text(
              "点击时间线说话人标签也可自动记住音色",
              "Click any timeline speaker badge to learn their voice")
          )
          .font(.system(size: 11))
          .foregroundStyle(Studio.tertiary)
        } else {
          Button(
            journal.pipelinePhase == .diarizing
              ? lang.text("正在校准历史…", "Calibrating history…")
              : lang.text("匹配历史记录", "Match History")
          ) {
            journal.scheduleHistoricalVoiceprintBackfill(
              preferredDayKey: journal.selectedDayKey, enrolledName: nil,
              reevaluateAutoLabeled: true)
          }
          .buttonStyle(.plain)
          .font(.system(size: 11, weight: .medium))
          .foregroundStyle(journal.pipelinePhase == .diarizing ? Studio.tertiary : Studio.blue)
          .disabled(journal.pipelinePhase == .diarizing)
        }
      }
      .padding(.horizontal, 4)

      GroupedCard {
        if !profiles.isEmpty {
          ForEach(Array(profiles.enumerated()), id: \.element.id) { _, profile in
            voiceprintRow(profile)
            FormDivider()
          }
        }

        // Bottom enrollment row: type name + record 5s sample
        VStack(alignment: .leading, spacing: 8) {
          HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
              Text(lang.text("录入新声纹", "Enroll Voiceprint"))
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Studio.white)
                .lineLimit(1)
              Text(
                lang.text(
                  "按音色记住说话人，后续录音自动复用此名称",
                  "Automatically reuse this name whenever the voice is heard again")
              )
              .font(.system(size: 11))
              .foregroundStyle(Studio.tertiary)
              .lineLimit(1)
              .truncationMode(.tail)
            }

            Spacer(minLength: 8)

            SingleLineTextField(
              placeholder: lang.text("输入姓名，如 我 / 张三", "Name, e.g. Me / Alex"),
              text: $newVoiceprintName,
              width: 164,
              onSubmit: {
                guard !journal.isRecordingVoiceprint && !journal.isProcessingVoiceprint else { return }
                let target = newVoiceprintName
                journal.enrollVoiceprintFromMic(name: target)
              })
              .disabled(journal.isRecordingVoiceprint || journal.isProcessingVoiceprint)

            if journal.isRecordingVoiceprint {
              Button(lang.text("取消", "Cancel")) {
                journal.cancelVoiceprintRecording()
              }
              .buttonStyle(VibeButtonStyle(height: 28))
            } else if journal.isProcessingVoiceprint {
              HStack(spacing: 8) {
                ProgressView()
                  .controlSize(.mini)
                  .scaleEffect(0.8)
                Text(lang.text("提取中…", "Saving…"))
                  .font(.system(size: 11.5))
                  .foregroundStyle(Studio.blue)
              }
              .padding(.horizontal, 8)
            } else {
              Button {
                let target = newVoiceprintName
                journal.enrollVoiceprintFromMic(name: target)
              } label: {
                HStack(spacing: 4) {
                  TablerIcon(glyph: .microphone, size: 12.5)
                  Text(lang.text("录 5 秒", "Record 5s"))
                }
              }
              .buttonStyle(
                VibeButtonStyle(
                  prominent: !newVoiceprintName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  height: 28))
              .disabled(newVoiceprintName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
          }

          if journal.isRecordingVoiceprint {
            HStack(spacing: 8) {
              GeometryReader { geo in
                ZStack(alignment: .leading) {
                  Capsule().fill(Studio.inset)
                  Capsule()
                    .fill(Studio.accent)
                    .frame(
                      width: max(8, geo.size.width * CGFloat(journal.voiceprintRecordProgress)))
                }
              }
              .frame(height: 4)
              Text(
                lang.text(
                  "请自然说话… \(max(1, Int(ceil((1 - journal.voiceprintRecordProgress) * 5))))s",
                  "Speak normally… \(max(1, Int(ceil((1 - journal.voiceprintRecordProgress) * 5))))s")
              )
              .font(.system(size: 11, design: .monospaced))
              .monospacedDigit()
              .foregroundStyle(Studio.blue)
            }
          } else if let err = journal.voiceprintError, !err.isEmpty {
            Text(err)
              .font(.system(size: 11))
              .foregroundStyle(Studio.amberText)
              .lineLimit(2)
          } else if profiles.contains(where: \.needsRecalibration) {
            Text(
              lang.text(
                "声纹引擎已升级：请在上方输入同名重录 5 秒，或在时间线上点选一次该说话人完成校准",
                "Voiceprint engine upgraded: re-record 5s under the same name or confirm one timeline clip to recalibrate")
            )
            .font(.system(size: 11))
            .foregroundStyle(Studio.amberText)
            .fixedSize(horizontal: false, vertical: true)
          }
        }
        .padding(.horizontal, Studio.cardPadding)
        .padding(.vertical, 12)
      }
    }
    .onChange(of: journal.voiceprintProfiles.count) {
      if !journal.isRecordingVoiceprint && !journal.isProcessingVoiceprint {
        newVoiceprintName = ""
      }
    }
  }

  private func voiceprintRow(_ profile: VoiceprintProfile) -> some View {
    let palette = SpeakerPalette.forIndex(profile.colorIndex)
    let isEditing = renamingProfileID == profile.id

    return HStack(spacing: 8) {
      Circle()
        .fill(palette.foreground)
        .frame(width: 8, height: 8)

      if isEditing {
        SingleLineTextField(
          placeholder: lang.text("说话人名称", "Speaker name"),
          text: $renameDraft,
          width: 164,
          onSubmit: {
            journal.renameVoiceprintProfile(id: profile.id, newName: renameDraft)
            renamingProfileID = nil
          })
      } else {
        Text(profile.name)
          .font(.system(size: 13, weight: .medium))
          .foregroundStyle(Studio.white)
          .lineLimit(1)
        if profile.needsRecalibration {
          StatusPill(text: lang.text("需重新校准", "Recalibrate"), tone: .amber)
            .help(
              lang.text(
                "旧版声纹已暂停自动匹配，重录 5 秒或在时间线上点选确认一次即可升级",
                "Legacy v1 voiceprint paused — re-record 5s or confirm one timeline clip to upgrade"))
        } else {
          let meta: String = {
            let base = lang.text(
              "\(profile.sampleCount) 段样本",
              "\(profile.sampleCount) \(profile.sampleCount == 1 ? "sample" : "samples")")
            if profile.correctionCount > 0 {
              return base + lang.text(
                " · 已校准 \(profile.correctionCount) 次",
                " · \(profile.correctionCount) calibrated")
            }
            return base
          }()
          Text(meta)
            .font(.system(size: 11))
            .monospacedDigit()
            .foregroundStyle(Studio.tertiary)
            .lineLimit(1)
        }
      }

      Spacer(minLength: 8)

      if isEditing {
        Button(lang.text("保存", "Save")) {
          journal.renameVoiceprintProfile(id: profile.id, newName: renameDraft)
          renamingProfileID = nil
        }
        .buttonStyle(VibeButtonStyle(prominent: true, height: 24))
        Button(lang.text("取消", "Cancel")) {
          renamingProfileID = nil
        }
        .buttonStyle(VibeButtonStyle(height: 24))
      } else {
        Button(lang.text("改名", "Rename")) {
          renameDraft = profile.name
          renamingProfileID = profile.id
        }
        .buttonStyle(VibeButtonStyle(height: 24))

        Button {
          journal.deleteVoiceprintProfile(id: profile.id)
        } label: {
          TablerIcon(glyph: .trash, size: 13)
            .foregroundStyle(Studio.tertiary)
            .frame(width: 24, height: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(lang.text("删除此说话人声纹", "Delete voiceprint"))
      }
    }
    .padding(.horizontal, Studio.cardPadding)
    .frame(height: Studio.rowHeightSingle)
  }

  private var summarySection: some View {
    VStack(alignment: .leading, spacing: Studio.sectionHeaderGap) {
      SectionHeading(title: lang.text("每日总结", "Daily Summary"))
      GroupedCard {
        FormRow(title: lang.text("引擎", "Engine"), showsDivider: true) {
          FitMenuPicker(
            options: SummaryProvider.allCases,
            selection: cfg.summaryProvider,
            title: { $0.title(lang) },
            onSelect: { val in journal.updateConfig { $0.summaryProvider = val } })
        }

        if cfg.summaryProvider.requiresModelSelection {
          FormRow(title: lang.text("模型", "Model"), showsDivider: true) {
            summaryModelPicker
          }

          FormRow(
            title: lang.text("思考强度", "Reasoning Effort"),
            subtitle: lang.text(
              "越高越细致，耗时也略长；日常推荐「中」",
              "Higher effort gives deeper summaries with slightly longer latency"),
            showsDivider: true
          ) {
            FitMenuPicker(
              options: cfg.supportedSummaryEfforts,
              selection: cfg.effectiveSummaryEffort,
              title: { $0.title(lang) },
              onSelect: { val in journal.updateConfig { $0.summaryEffort = val } })
          }
        }

        FormRow(
          title: lang.text("本机 CLI", "Local CLI"),
          subtitle: lang.text(
            "无需 API 密钥即可调用本机工具总结 · 点击刷新状态",
            "Summarize with local CLIs without API keys · click to re-check"),
          showsDivider: false
        ) {
          HStack(spacing: 8) {
            StatusPill(
              text: "claude",
              tone: model.cliStatus.claude ? .green : .muted,
              filledDot: model.cliStatus.claude)
            StatusPill(
              text: "agy",
              tone: model.cliStatus.agy ? .green : .muted,
              filledDot: model.cliStatus.agy)
            StatusPill(
              text: "codex",
              tone: model.cliStatus.codex ? .green : .muted,
              filledDot: model.cliStatus.codex)
          }
          .onTapGesture { model.refreshCLIStatus() }
          .help(lang.text("点击重新检测本机 CLI 可用状态", "Click to re-check local CLI binaries"))
        }
      }
    }
  }

  @ViewBuilder
  private var summaryModelPicker: some View {
    switch cfg.summaryProvider {
    case .claudeCLI:
      FitMenuPicker(
        options: ClaudeCLIModel.allCases,
        selection: cfg.claudeCLIModel,
        title: { $0.title(lang) },
        onSelect: { val in journal.updateConfig { $0.claudeCLIModel = val } })
    case .codexCLI:
      FitMenuPicker(
        options: CodexCLIModel.allCases,
        selection: cfg.codexCLIModel,
        title: { $0.title(lang) },
        onSelect: { val in journal.updateConfig { $0.codexCLIModel = val } })
    case .agyCLI:
      FitMenuPicker(
        options: AgyCLIModel.allCases,
        selection: cfg.agyCLIModel,
        title: { $0.title(lang) },
        onSelect: { val in journal.updateConfig { $0.agyCLIModel = val } })
    case .openAI:
      FitMenuPicker(
        options: OpenAISummaryModel.allCases,
        selection: cfg.summaryOpenAIModel,
        title: { $0.title(lang) },
        onSelect: { val in journal.updateConfig { $0.summaryOpenAIModel = val } })
    case .anthropic:
      FitMenuPicker(
        options: AnthropicSummaryModel.allCases,
        selection: cfg.summaryAnthropicModel,
        title: { $0.title(lang) },
        onSelect: { val in journal.updateConfig { $0.summaryAnthropicModel = val } })
    case .gemini:
      FitMenuPicker(
        options: GeminiSummaryModel.allCases,
        selection: cfg.summaryGeminiModel,
        title: { $0.title(lang) },
        onSelect: { val in journal.updateConfig { $0.summaryGeminiModel = val } })
    case .none:
      EmptyView()
    }
  }

  private var apiKeysSection: some View {
    VStack(alignment: .leading, spacing: Studio.sectionHeaderGap) {
      SectionHeading(
        title: lang.text("API 密钥", "API Keys"),
        trailing: lang.text("安全存储于钥匙串", "Stored securely in Keychain"),
        trailingIcon: .key)

      GroupedCard {
        keyRow(.openAI, text: $openAIKey, showsDivider: true)
        keyRow(.anthropic, text: $anthropicKey, showsDivider: true)
        keyRow(.gemini, text: $geminiKey, showsDivider: true)
        keyRow(.doubao, text: $doubaoKey, showsDivider: false)
      }
    }
  }

  private func keyRow(_ account: SecretAccount, text: Binding<String>, showsDivider: Bool)
    -> some View
  {
    let state = keyStates[account] ?? .idle
    let isVerifying = state == .verifying
    let isVerified = state == .verified
    let failedInfo: (short: String, detail: String)? = {
      if case .failed(let short, let detail) = state { return (short, detail) }
      return nil
    }()

    return VStack(spacing: 0) {
      HStack(spacing: 8) {
        Text(account.title(lang))
          .font(.system(size: 13, weight: .medium))
          .foregroundStyle(Studio.white)
          .lineLimit(1)
        Spacer(minLength: 8)

        SecretKeyField(
          placeholder: account.placeholder(lang),
          text: text,
          hasError: failedInfo != nil,
          onSubmit: { verifyAndSave(account: account, value: text.wrappedValue) }
        )
        .onChange(of: text.wrappedValue) {
          if case .failed = keyStates[account] {
            keyStates[account] = .idle
          }
        }

        Button {
          verifyAndSave(account: account, value: text.wrappedValue)
        } label: {
          if isVerifying {
            ProgressView()
              .controlSize(.mini)
              .scaleEffect(0.8)
              .frame(minWidth: 42)
          } else if isVerified {
            HStack(spacing: 4) {
              TablerIcon(glyph: .check, size: 12.5, strokeWidth: 2.3)
              Text(lang.text("已通过", "OK"))
            }
            .foregroundStyle(Studio.green)
            .frame(minWidth: 42)
          } else if let err = failedInfo {
            HStack(spacing: 4) {
              TablerIcon(glyph: .alertTriangle, size: 12, strokeWidth: 2.0)
              Text(err.short)
                .lineLimit(1)
            }
            .foregroundStyle(Studio.red)
          } else {
            Text(lang.text("保存", "Save"))
              .frame(minWidth: 42)
          }
        }
        .buttonStyle(
          KeyActionButtonStyle(
            tone: failedInfo != nil ? .red : (isVerified ? .green : .neutral)))
        .disabled(isVerifying)
        .help(failedInfo?.detail ?? lang.text("检测密钥有效性并保存到钥匙串", "Verify API key and save to Keychain"))
      }
      .padding(.horizontal, Studio.cardPadding)
      .frame(height: Studio.rowHeightSingle)

      if let err = failedInfo, !err.detail.isEmpty {
        HStack(spacing: 8) {
          Spacer(minLength: 0)
          Text(err.detail)
            .font(.system(size: 11))
            .foregroundStyle(Studio.red)
            .lineLimit(2)
            .multilineTextAlignment(.trailing)
        }
        .padding(.horizontal, Studio.cardPadding)
        .padding(.bottom, 12)
      }

      if showsDivider {
        FormDivider()
      }
    }
  }

  private func verifyAndSave(account: SecretAccount, value: String) {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty {
      _ = KeychainStore.write("", for: account)
      keyStates[account] = .verified
      DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
        if keyStates[account] == .verified { keyStates[account] = .idle }
      }
      return
    }
    guard !model.preview else {
      keyStates[account] = .verified
      return
    }
    keyStates[account] = .verifying
    let currentDoubao = cfg.transcriptionDoubaoModel
    let currentLang = lang
    Task {
      let result = await APIKeyValidator.validate(
        account: account, key: trimmed, doubaoModel: currentDoubao, language: currentLang)
      await MainActor.run {
        if result.ok {
          _ = KeychainStore.write(trimmed, for: account)
          keyStates[account] = .verified
          DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            if keyStates[account] == .verified { keyStates[account] = .idle }
          }
        } else {
          keyStates[account] = .failed(short: result.shortBadge, detail: result.detail)
        }
      }
    }
  }

  private func loadSecrets() {
    guard !model.preview else {
      openAIKey = "sk-vibemic-preview-key"
      return
    }
    openAIKey = KeychainStore.read(.openAI)
    anthropicKey = KeychainStore.read(.anthropic)
    geminiKey = KeychainStore.read(.gemini)
    doubaoKey = KeychainStore.read(.doubao)
  }
}

// =========================================================================
// TAB 4: Device & Audio Pane (Artboard 04)
// =========================================================================

private struct DeviceAudioPane: View {
  @ObservedObject var model: AppModel
  private var lang: AppLanguage { model.language }
  private var health: InterfaceHealth { model.interfaceHealth }
  private var primaryTX: Telemetry.Transmitter? { model.telemetry?.transmitters.first }

  var body: some View {
    VStack(spacing: 0) {
      PaneHeader(lang.text("设备与音频", "Device & Audio")) {
        Button(lang.text("重新检查", "Recheck")) {
          model.recheckHardware()
        }
        .buttonStyle(VibeButtonStyle(height: 28))
      }

      ScrollView {
        VStack(alignment: .leading, spacing: Studio.sectionGap) {
          supportedFamilySection
          hardwareCardsSection
          if let issue = model.issue {
            issueBanner(issue)
          }
          usbDiagnosticsSection
          audioInputSection
        }
        .padding(.horizontal, Studio.contentPadding)
        .padding(.vertical, Studio.paneVerticalPadding)
      }
    }
  }

  private var hardwareCardsSection: some View {
    VStack(alignment: .leading, spacing: Studio.sectionHeaderGap) {
      SectionHeading(title: lang.text("硬件状态", "Hardware Status"))
      HStack(spacing: 16) {
        // Left: Transmitter Card
        GroupedCard {
          VStack(spacing: 0) {
            HStack {
              Text(
                primaryTX.map { lang.text("发射器 · TX\($0.slot)", "Transmitter · TX\($0.slot)") }
                  ?? lang.text("发射器 · TX", "Transmitter · TX")
              )
              .font(.system(size: 13.5, weight: .semibold))
              Spacer()
              StatusPill(
                text: primaryTX != nil
                  ? lang.text("已连接", "Connected")
                  : lang.text("未连接", "Offline"),
                tone: primaryTX != nil ? .green : .muted)
            }
            .padding(.horizontal, Studio.cardPadding)
            .frame(height: Studio.rowHeightSingle)
            FormDivider()

            VStack(spacing: 0) {
              metricRow(lang.text("电量", "Battery")) {
                if let tx = primaryTX {
                  HStack(spacing: 8) {
                    BatteryGauge(title: "TX", battery: tx.battery, language: lang, showsTitle: false)
                    Text(tx.battery.ratioText)
                      .font(.system(size: 12.5, weight: .medium))
                      .monospacedDigit()
                      .foregroundStyle(tx.battery.charging ? Studio.green : Studio.white)
                  }
                } else {
                  Text("—").font(.system(size: 12.5)).foregroundStyle(Studio.tertiary)
                }
              }

              metricRow(lang.text("降噪", "Noise Reduction")) {
                Text(primaryTX?.noiseText(lang) ?? "—")
                  .font(.system(size: 12.5, weight: .medium))
                  .foregroundStyle(primaryTX != nil ? Studio.white : Studio.tertiary)
              }

              metricRow(lang.text("内录空间", "Storage")) {
                if let pct = primaryTX?.storage {
                  HStack(spacing: 8) {
                    GeometryReader { geo in
                      ZStack(alignment: .leading) {
                        Capsule().fill(Studio.inset)
                        Capsule()
                          .fill(pct <= 15 ? Studio.amber : Studio.green)
                          .frame(width: max(4, geo.size.width * CGFloat(pct) / 100.0))
                      }
                    }
                    .frame(width: 72, height: 6)
                    Text("\(pct)%")
                      .font(.system(size: 12, weight: .medium))
                      .monospacedDigit()
                      .foregroundStyle(Studio.white)
                  }
                } else {
                  Text("—").font(.system(size: 12.5)).foregroundStyle(Studio.tertiary)
                }
              }
            }
            .padding(.vertical, 8)
          }
        }
        .frame(maxWidth: .infinity)

        // Right: Receiver Card
        GroupedCard {
          VStack(spacing: 0) {
            HStack {
              Text(lang.text("接收器 · RX", "Receiver · RX"))
                .font(.system(size: 13.5, weight: .semibold))
              Spacer()
              StatusPill(
                text: health.attached
                  ? (model.issue != nil ? lang.text("异常", "Fault") : lang.text("正常", "Ready"))
                  : lang.text("未接入", "Unplugged"),
                tone: health.attached ? (model.issue != nil ? .amber : .green) : .muted)
            }
            .padding(.horizontal, Studio.cardPadding)
            .frame(height: Studio.rowHeightSingle)
            FormDivider()

            VStack(spacing: 0) {
              metricRow(lang.text("电量", "Battery")) {
                if let rx = model.telemetry?.receiver {
                  HStack(spacing: 8) {
                    BatteryGauge(title: "RX", battery: rx, language: lang, showsTitle: false)
                    Text(rx.ratioText)
                      .font(.system(size: 12.5, weight: .medium))
                      .monospacedDigit()
                      .foregroundStyle(rx.charging ? Studio.green : Studio.white)
                  }
                } else {
                  Text("—").font(.system(size: 12.5)).foregroundStyle(Studio.tertiary)
                }
              }

              metricRow(lang.text("模式", "Channel Mode")) {
                Text(
                  health.attached
                    ? (health.channelCompatible
                      ? lang.text("单 / 双声道", "Mono / Stereo")
                      : lang.text("四声道（不兼容）", "Quad (Unsupported)"))
                    : "—"
                )
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(
                  !health.attached
                    ? Studio.tertiary : (health.channelCompatible ? Studio.white : Studio.amber))
              }

              metricRow("USB ID") {
                Text(verbatim: health.usbIDHex)
                  .font(.system(size: 12, design: .monospaced))
                  .monospacedDigit()
                  .foregroundStyle(Studio.secondary)
              }
            }
            .padding(.vertical, 8)
          }
        }
        .frame(maxWidth: .infinity)
      }
    }
  }

  private func metricRow<Value: View>(_ title: String, @ViewBuilder value: () -> Value) -> some View
  {
    HStack {
      Text(title)
        .font(.system(size: 12.5))
        .foregroundStyle(Studio.secondary)
      Spacer()
      value()
    }
    .padding(.horizontal, Studio.cardPadding)
    .frame(height: 32)
  }

  private func issueBanner(_ issue: DeviceIssue) -> some View {
    HStack(alignment: .top, spacing: 12) {
      TablerIcon(glyph: .alertTriangle, size: 16)
        .foregroundStyle(Studio.amber)
      VStack(alignment: .leading, spacing: 4) {
        Text(issue.title(lang))
          .font(.system(size: 12.5, weight: .semibold))
          .foregroundStyle(Studio.amberText)
        Text(issue.advice(lang))
          .font(.system(size: 11.5))
          .foregroundStyle(Studio.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
      Spacer(minLength: 0)
    }
    .padding(.horizontal, Studio.cardPadding)
    .padding(.vertical, 12)
    .background(
      Studio.amberSoft,
      in: RoundedRectangle(cornerRadius: Studio.Radius.card, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: Studio.Radius.card, style: .continuous)
        .strokeBorder(Studio.amberBorder, lineWidth: 1))
  }

  private var usbDiagnosticsSection: some View {
    let audioBadge: (String, StatusTone, Bool) =
      !health.attached
      ? (lang.text("未连接", "Offline"), .muted, false)
      : health.usbAudio
        ? (lang.text("正常", "Ready"), .green, true)
        : (lang.text("异常", "Missing"), .amber, true)

    let hidBadge: (String, StatusTone, Bool) =
      !health.attached
      ? (lang.text("未连接", "Offline"), .muted, false)
      : health.hidButtons
        ? (lang.text("正常", "Ready"), .green, true)
        : (lang.text("异常", "Missing"), .amber, true)

    let djiCtrlBadge: (String, StatusTone, Bool) = {
      guard health.attached else { return (lang.text("未连接", "Offline"), .muted, false) }
      if health.djiControl { return (lang.text("正常", "Ready"), .green, true) }
      if let detected = health.detectedModel, detected != .mic3 {
        return (lang.text("此机型不支持", "Not Supported"), .muted, false)
      }
      return (lang.text("不可用", "Unavailable"), .amber, true)
    }()

    let channelBadge: (String, StatusTone, Bool) =
      !health.attached
      ? (lang.text("未连接", "Offline"), .muted, false)
      : health.channelCompatible
        ? (lang.text("兼容", "Compatible"), .green, true)
        : (lang.text("四声道不兼容", "Quad Unsupported"), .amber, true)

    return VStack(alignment: .leading, spacing: Studio.sectionHeaderGap) {
      SectionHeading(
        title: lang.text("USB 接口诊断", "USB Interface Diagnostics"),
        trailing: health.allReady ? lang.text("全部就绪", "All Ready") : nil)
      GroupedCard {
        FormRow(
          title: lang.text("USB 音频", "USB Audio"),
          subtitle: lang.text(
            "接收器麦克风音频输入通道，用于通话与每日录音",
            "USB microphone audio interface for calls and Daily Journal"),
          showsDivider: true
        ) {
          StatusPill(text: audioBadge.0, tone: audioBadge.1, filledDot: audioBadge.2)
        }

        FormRow(
          title: lang.text("HID 按键", "HID Buttons"),
          subtitle: lang.text(
            "配对键硬件事件接口，用于触发全局快捷键",
            "HID interface delivering Link button shortcut events"),
          showsDivider: true
        ) {
          StatusPill(text: hidBadge.0, tone: hidBadge.1, filledDot: hidBadge.2)
        }

        FormRow(
          title: lang.text("DJI 控制通道", "DJI Control Channel"),
          subtitle: lang.text(
            "电源键事件与电量、降噪、内录空间状态（仅 DJI Mic 3）",
            "Power button events, battery, noise & storage telemetry (Mic 3)"),
          showsDivider: true
        ) {
          StatusPill(text: djiCtrlBadge.0, tone: djiCtrlBadge.1, filledDot: djiCtrlBadge.2)
        }

        FormRow(
          title: lang.text("声道模式", "Channel Mode"),
          subtitle: lang.text(
            "需设为单声道或双声道才能触发按键，四声道不支持",
            "Mono or stereo required for button control; quad is unsupported"),
          showsDivider: false
        ) {
          StatusPill(text: channelBadge.0, tone: channelBadge.1, filledDot: channelBadge.2)
        }
      }
    }
  }

  private var audioInputSection: some View {
    VStack(alignment: .leading, spacing: Studio.sectionHeaderGap) {
      SectionHeading(title: lang.text("音频输入", "Audio Input"))
      GroupedCard {
        FormRow(
          title: lang.text("发射器连上时自动切换麦克风", "Auto-Switch Mic on Transmitter Connect"),
          subtitle: lang.text(
            "发射器开机自动设为系统输入，关机或断开后恢复原麦克风",
            "Switch system input when TX connects and restore when disconnected"),
          showsDivider: true
        ) {
          Toggle(
            "",
            isOn: Binding(get: { model.selectsMic }, set: { model.setSelectsMic($0) })
          )
          .toggleStyle(.switch)
          .labelsHidden()
          .controlSize(.small)
        }

        FormRow(title: lang.text("当前系统默认输入", "System Default Input"), showsDivider: false) {
          StatusPill(
            text: model.currentInputName.isEmpty ? "—" : model.currentInputName,
            tone: model.currentInputName.isEmpty ? .muted : .blue)
        }
      }
    }
  }

  private var supportedFamilySection: some View {
    VStack(alignment: .leading, spacing: Studio.sectionHeaderGap) {
      HStack(alignment: .firstTextBaseline) {
        Text(lang.text("支持机型", "Supported Models"))
          .font(.system(size: 12, weight: .semibold))
          .foregroundStyle(Studio.secondary)
        Spacer()
        if model.isAutoDetectedModel {
          Text(lang.text("自动识别 DJI USB 接收器", "Auto-detects DJI USB receivers"))
            .font(.system(size: 11))
            .foregroundStyle(Studio.tertiary)
        } else {
          Button(lang.text("恢复自动识别", "Reset to Auto")) {
            model.selectModel(nil)
          }
          .buttonStyle(.plain)
          .font(.system(size: 11, weight: .medium))
          .foregroundStyle(Studio.blue)
        }
      }
      .padding(.horizontal, 4)
      // Concentric: Card R=12 -> pad 4 -> Active Tile R=8 (8 + 4 = 12 EXACT)
      GroupedCard {
        HStack(spacing: 4) {
          ForEach(MicModel.allCases) { item in
            let selected = item == model.displayedModel
            Button {
              model.selectModel(item)
            } label: {
              HStack(spacing: 4) {
                if let img = ModelPosterCache.restImage(for: item) {
                  Image(nsImage: img)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 30, height: 28)
                }
                Text(verbatim: item.shortTitle)
                  .font(.system(size: 11.5, weight: .medium))
                  .foregroundStyle(selected ? Studio.blue : Studio.secondary)
                  .lineLimit(1)
              }
              .frame(maxWidth: .infinity)
              .frame(height: 44)
              .background(
                selected ? Studio.accentSoft : Color.clear,
                in: RoundedRectangle(cornerRadius: Studio.Radius.tile, style: .continuous))
              .overlay(
                RoundedRectangle(cornerRadius: Studio.Radius.tile, style: .continuous)
                  .strokeBorder(selected ? Studio.accentBorder : Color.clear, lineWidth: 1))
              .contentShape(RoundedRectangle(cornerRadius: Studio.Radius.tile, style: .continuous))
            }
            .buttonStyle(.plain)
          }
        }
        .padding(4)
      }
    }
  }
}

// =========================================================================
// TAB 5: General & Permissions Pane (Artboard 05)
// =========================================================================

private struct GeneralPane: View {
  @ObservedObject var model: AppModel
  @ObservedObject var journal: DailyJournal
  let onCheckForUpdates: () -> Void
  @State private var loginEnabled = LoginItem.status == .enabled

  private var lang: AppLanguage { model.language }

  private var versionText: String {
    let raw =
      Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.2.10"
    return "v\(raw)"
  }

  var body: some View {
    VStack(spacing: 0) {
      PaneHeader(lang.text("通用与权限", "General"))

      ScrollView {
        VStack(alignment: .leading, spacing: Studio.sectionGap) {
          startupSection
          permissionsSection
          aboutSection
        }
        .padding(.horizontal, Studio.contentPadding)
        .padding(.vertical, Studio.paneVerticalPadding)
      }
    }
    .onAppear {
      loginEnabled = LoginItem.status == .enabled
      model.refresh()
    }
  }

  private var startupSection: some View {
    VStack(alignment: .leading, spacing: Studio.sectionHeaderGap) {
      SectionHeading(title: lang.text("启动与外观", "Startup & Appearance"))
      GroupedCard {
        FormRow(
          title: LoginItem.title(lang),
          subtitle: lang.text(
            "开机后在菜单栏静默启动，不弹出主窗口",
            "Launch quietly in the menu bar on login without opening a window"),
          showsDivider: true
        ) {
          Toggle(
            "",
            isOn: Binding(
              get: { model.preview ? true : loginEnabled },
              set: { _ in
                guard !model.preview else { return }
                LoginItem.toggle(lang)
                loginEnabled = LoginItem.status == .enabled
              })
          )
          .toggleStyle(.switch)
          .labelsHidden()
          .controlSize(.small)
        }

        FormRow(
          title: lang.text("启动后自动开始监听", "Start Listening on Launch"),
          subtitle: lang.text(
            "打开应用即启用麦克风按键控制，无需手动点击",
            "Enable mic button shortcuts automatically when VibeMic launches"),
          showsDivider: true
        ) {
          Toggle(
            "",
            isOn: Binding(get: { model.listensOnLaunch }, set: { model.setListensOnLaunch($0) })
          )
          .toggleStyle(.switch)
          .labelsHidden()
          .controlSize(.small)
        }

        FormRow(title: lang.text("语言", "Language"), showsDivider: false) {
          Picker(
            "",
            selection: Binding(get: { model.language }, set: { model.setLanguage($0) })
          ) {
            Text(verbatim: "中文").tag(AppLanguage.chinese)
            Text(verbatim: "English").tag(AppLanguage.english)
          }
          .labelsHidden()
          .pickerStyle(.segmented)
          .frame(width: 140)
        }
      }
    }
  }

  private var permissionsSection: some View {
    VStack(alignment: .leading, spacing: Studio.sectionHeaderGap) {
      SectionHeading(title: lang.text("系统权限", "System Permissions"))
      GroupedCard {
        permissionRow(
          title: lang.text("辅助功能", "Accessibility"),
          subtitle: lang.text(
            "用于向当前应用发送麦克风映射的快捷键",
            "Required to send mapped keyboard shortcuts to active apps"),
          granted: model.preview ? true : model.trusted,
          showsDivider: true,
          action: { model.requestAccessibility() })

        permissionRow(
          title: lang.text("输入监控", "Input Monitoring"),
          subtitle: lang.text(
            "用于接收 DJI 接收器配对键的 HID 按键事件",
            "Required to receive Link button HID events from the receiver"),
          granted: model.preview ? true : model.monitored,
          showsDivider: true,
          action: { model.requestInputMonitoring() })

        permissionRow(
          title: lang.text("麦克风", "Microphone"),
          subtitle: lang.text(
            "用于每日录音采集你本人的语音内容",
            "Required to record your voice for Daily Journal"),
          granted: model.preview ? false : journal.micAuthorized,
          showsDivider: true,
          action: { journal.requestMicrophoneAccess() })

        systemAudioPermissionRow
      }
    }
  }

  private var systemAudioPermissionRow: some View {
    let state = model.preview ? SystemAudioState.receivingAudio : journal.systemAudioState
    let badge: (String, StatusTone, Bool) = {
      switch state {
      case .receivingAudio:
        return (lang.text("已允许", "Allowed"), .green, true)
      case .failed:
        return (lang.text("需授权", "Needs Access"), .amber, true)
      case .active:
        return (lang.text("监听中", "Active"), .violet, true)
      case .inactive:
        return (lang.text("按需授权", "On Demand"), .muted, false)
      }
    }()
    return FormRow(
      title: lang.text("系统音频录制", "System Audio Recording"),
      subtitle: lang.text(
        "用于采集会议、通话或视频中对方的人声（无需录屏权限）",
        "Captures remote voices from calls & videos without Screen Recording"),
      showsDivider: false
    ) {
      HStack(spacing: 8) {
        StatusPill(text: badge.0, tone: badge.1, filledDot: badge.2)
        if state != .receivingAudio {
          Button(lang.text("系统设置…", "Settings…")) {
            journal.openSystemAudioPrivacySettings()
          }
          .buttonStyle(VibeButtonStyle(prominent: state != .inactive && state != .active, height: 28))
          .disabled(model.recording)
        }
      }
    }
  }

  private func permissionRow(
    title: String, subtitle: String, granted: Bool, showsDivider: Bool, action: @escaping () -> Void
  ) -> some View {
    FormRow(title: title, subtitle: subtitle, showsDivider: showsDivider) {
      HStack(spacing: 8) {
        StatusPill(
          text: granted ? lang.text("已允许", "Allowed") : lang.text("未授权", "Not Allowed"),
          tone: granted ? .green : .amber)
        if !granted {
          Button(lang.text("允许访问…", "Allow…"), action: action)
            .buttonStyle(VibeButtonStyle(prominent: true, height: 28))
            .disabled(model.recording)
        }
      }
    }
  }

  private var aboutSection: some View {
    VStack(alignment: .leading, spacing: Studio.sectionHeaderGap) {
      SectionHeading(title: lang.text("关于", "About"))
      GroupedCard {
        HStack(spacing: 8) {
          Text(verbatim: "VibeMic")
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(Studio.white)
          Text(verbatim: versionText)
            .font(.system(size: 12, design: .monospaced))
            .foregroundStyle(Studio.secondary)
          Spacer()
          Button(lang.text("检查更新…", "Check for Updates…"), action: onCheckForUpdates)
            .buttonStyle(VibeButtonStyle(height: 28))
            .disabled(model.preview)
        }
        .padding(.horizontal, Studio.cardPadding)
        .frame(height: Studio.rowHeightSingle)
      }
    }
  }
}
