import AppKit
import SwiftUI

struct DailyJournalPane: View {
  @ObservedObject var model: AppModel
  @ObservedObject var journal: DailyJournal
  @Environment(\.accessibilityReduceMotion) private var reduced

  @StateObject private var player = SegmentAudioPlayer()
  @State private var hoveredSegmentID: String?
  @State private var expandedSegmentID: String?
  @State private var copiedSegmentID: String?
  @State private var hoveringLiveTile = false
  @State private var namingTurnTarget: SpeakerNamingTarget?

  private struct SpeakerNamingTarget: Identifiable, Equatable {
    let segmentID: String
    let rawSpeaker: String
    let orderIndex: Int
    let source: RecordingSource
    var id: String { "\(segmentID)::\(rawSpeaker)" }
  }

  init(model: AppModel, journal: DailyJournal, initialExpandedID: String? = nil) {
    self.model = model
    self.journal = journal
    _expandedSegmentID = State(initialValue: initialExpandedID)
  }

  private var lang: AppLanguage { model.language }
  private var manifest: DailyManifest { journal.selectedManifest }
  private var hasMergedAudioForDay: Bool {
    model.preview || FileManager.default.fileExists(atPath: journal.selectedMergedAudioURL.path)
  }

  private var captureStatus: (text: String, tone: StatusTone) {
    if journal.isCapturing {
      return (lang.text("录制中", "Recording"), .red)
    }
    if journal.config.enabled {
      return (lang.text("待命", "Standby"), .green)
    }
    return (lang.text("已关闭", "Off"), .muted)
  }

  /// Dedicated transcription / pipeline status capsule independent from capture state so
  /// transcribing never fights with or flickers behind the recording pill.
  private var pipelineStatus: (text: String, tone: StatusTone, filledDot: Bool)? {
    switch journal.pipelinePhase {
    case .transcribing:
      let suffix = journal.pendingJobCount > 1 ? " · \(journal.pendingJobCount)" : ""
      return (lang.text("转录中", "Transcribing") + suffix, .blue, true)
    case .diarizing:
      return (lang.text("识别说话人", "Diarizing"), .violet, true)
    case .importing:
      return (lang.text("导入中", "Importing"), .amber, true)
    case .summarizing:
      return (lang.text("总结中", "Summarizing"), .blue, true)
    case .idle:
      guard journal.config.enabled else { return nil }
      return (lang.text("转录空闲", "Idle"), .muted, false)
    }
  }

  private var activeEngineBadge: String {
    switch journal.config.transcriptionProvider {
    case .appleOffline:
      return lang.text("Apple 本地离线", "Apple On-Device")
    case .doubao:
      return lang.text("豆包语音", "Doubao") + " · " + journal.config.transcriptionDoubaoModel.title(lang)
    case .gemini:
      return "Gemini · " + journal.config.transcriptionGeminiModel.title(lang)
    case .openAI:
      return "OpenAI · " + journal.config.transcriptionOpenAIModel.title(lang)
    }
  }

  private var summaryDisplay: (text: String, done: Bool) {
    if let updated = manifest.summaryUpdatedAt, manifest.summaryMarkdown != nil {
      return (Self.timeFormatter.string(from: updated), true)
    }
    if manifest.summaryMarkdown != nil {
      return (lang.text("已生成", "Ready"), true)
    }
    return ("—", false)
  }

  var body: some View {
    VStack(spacing: 0) {
      PaneHeader(lang.text("每日录音", "Daily Journal")) {
        dateSwitcherControl

        Toggle(
          lang.text("每日录音", "Daily Journal"),
          isOn: Binding(
            get: { journal.config.enabled },
            set: { journal.setEnabled($0) })
        )
        .toggleStyle(.switch)
        .labelsHidden()
        .controlSize(.small)
      }

      ScrollView {
        VStack(alignment: .leading, spacing: Studio.sectionGap) {
          timelineSection
          dayOverviewSection
          systemAudioSection
          storageSection
        }
        .padding(.horizontal, Studio.contentPadding)
        .padding(.vertical, Studio.paneVerticalPadding)
      }
    }
    .onAppear {
      journal.refreshAvailableDays()
      journal.refreshVoiceprintProfiles()
    }
    .onChange(of: journal.selectedDayKey) {
      player.stop()
      expandedSegmentID = nil
      namingTurnTarget = nil
    }
    .onDisappear {
      player.stop()
    }
  }

  private var dateSwitcherControl: some View {
    HStack(spacing: 4) {
      Button {
        journal.selectOlderDay()
      } label: {
        TablerIcon(glyph: .chevronLeft, size: 13, strokeWidth: 2.0)
          .foregroundStyle(journal.canSelectOlderDay ? Studio.white : Studio.disabled)
          .frame(width: 24, height: 28)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .disabled(!journal.canSelectOlderDay)
      .help(lang.text("前一天", "Previous recorded day"))

      Menu {
        if !journal.isViewingToday {
          Button {
            journal.selectToday()
          } label: {
            Text(lang.text("回到今天 (\(journal.todayDayKey))", "Jump to Today (\(journal.todayDayKey))"))
          }
          Divider()
        }
        ForEach(journal.availableDayKeys, id: \.self) { day in
          Button {
            journal.selectDay(day)
          } label: {
            HStack {
              Text(
                day == journal.todayDayKey
                  ? "\(day) · \(lang.text("今天", "Today"))"
                  : day)
              if day == journal.selectedDayKey {
                Image(systemName: "checkmark")
              }
            }
          }
        }
      } label: {
        HStack(spacing: 4) {
          TablerIcon(glyph: .calendar, size: 13)
            .foregroundStyle(journal.isViewingToday ? Studio.secondary : Studio.blue)
          Text(
            journal.isViewingToday
              ? "\(journal.selectedDayKey) · \(lang.text("今天", "Today"))"
              : journal.selectedDayKey
          )
          .font(.system(size: 12, weight: .medium, design: .monospaced))
          .monospacedDigit()
          .foregroundStyle(Studio.white)
        }
      }
      .menuStyle(.borderlessButton)
      .fixedSize()
      .padding(.horizontal, 8)
      .frame(height: 28)

      Button {
        journal.selectNewerDay()
      } label: {
        TablerIcon(glyph: .chevronRight, size: 13, strokeWidth: 2.0)
          .foregroundStyle(journal.canSelectNewerDay ? Studio.white : Studio.disabled)
          .frame(width: 24, height: 28)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .disabled(!journal.canSelectNewerDay)
      .help(lang.text("后一天", "Next recorded day"))
    }
    .padding(.horizontal, 4)
    .frame(height: 28)
    .background(
      Studio.ctrlFill,
      in: RoundedRectangle(cornerRadius: Studio.Radius.control, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: Studio.Radius.control, style: .continuous)
        .strokeBorder(
          journal.isViewingToday ? Studio.ctrlBorder : Studio.accentBorder,
          lineWidth: 1))
  }

  // MARK: - Section 2: Selected Day Overview

  private var dayOverviewSection: some View {
    VStack(alignment: .leading, spacing: Studio.sectionHeaderGap) {
      SectionHeading(
        title: journal.isViewingToday
          ? lang.text("当日概览", "Day Overview")
          : lang.text("历史概览", "Archive Overview"),
        trailing: manifest.dayKey,
        monospacedTrailing: true)

      GroupedCard {
        VStack(alignment: .leading, spacing: 12) {
          // Top strip: capture/archive status pills + 18-bar meter
          HStack(spacing: 8) {
            if journal.isViewingToday {
              StatusPill(text: captureStatus.text, tone: captureStatus.tone)
              if let pipe = pipelineStatus {
                StatusPill(text: pipe.text, tone: pipe.tone, filledDot: pipe.filledDot)
              }
              Spacer()
              LiveWaveformBars(
                level: journal.isCapturing ? journal.liveLevel : (model.preview ? 0.72 : 0),
                active: journal.isCapturing || model.preview)
            } else {
              StatusPill(
                text: lang.text("历史记录", "Archive"),
                tone: .blue, filledDot: false)
              if let pipe = pipelineStatus, journal.pipelinePhase != .idle {
                StatusPill(text: pipe.text, tone: pipe.tone, filledDot: pipe.filledDot)
              }
              Spacer()
              Button(lang.text("回到今天", "Back to Today")) {
                journal.selectToday()
              }
              .buttonStyle(VibeButtonStyle(height: 24))
            }
          }

        // Middle KPI row (4 inset tiles R=8)
        HStack(spacing: 8) {
          kpiTile(
            title: lang.text("有效人声", "Voiced"),
            value: Self.formatDuration(manifest.totalVoicedSeconds),
            accent: false
          ) {
            GeometryReader { geo in
              ZStack(alignment: .leading) {
                Capsule().fill(Color(white: 0.20))
                Capsule()
                  .fill(Studio.accent)
                  .frame(width: max(4, geo.size.width * CGFloat(manifest.voicedRatio)))
              }
            }
            .frame(height: 3)
          }

          if journal.config.captureSystemAudio || manifest.systemAudioCount > 0 {
            kpiTile(
              title: lang.text("实时录制", "Live Capture"),
              value: lang.text(
                "\(manifest.liveCount + manifest.systemAudioCount) 段",
                "\(manifest.liveCount + manifest.systemAudioCount)"),
              accent: false,
              highlighted: hoveringLiveTile
            ) { EmptyView() }
            .background(
              HoverBreakdownOverlay(
                items: [
                  HoverBreakdownItem(
                    color: Studio.blue,
                    label: lang.text("麦克风", "Microphone"),
                    value: lang.text("\(manifest.liveCount) 段", "\(manifest.liveCount)")),
                  HoverBreakdownItem(
                    color: Studio.violet,
                    label: lang.text("电脑音频", "System Audio"),
                    value: lang.text(
                      "\(manifest.systemAudioCount) 段", "\(manifest.systemAudioCount)")),
                ],
                onHoverChange: { hovering in
                  hoveringLiveTile = hovering
                }))
          } else {
            kpiTile(
              title: lang.text("实时麦克风", "Live Mic"),
              value: lang.text("\(manifest.liveCount) 段", "\(manifest.liveCount)"),
              accent: false
            ) { EmptyView() }
          }

          kpiTile(
            title: lang.text("发射器内录", "TX Internal"),
            value: lang.text("\(manifest.internalCount) 段", "\(manifest.internalCount)"),
            trailingNote: manifest.skippedOverlaps.isEmpty
              ? nil
              : lang.text(
                "去重 \(manifest.skippedOverlaps.count)",
                "Dedup \(manifest.skippedOverlaps.count)"),
            accent: false
          ) { EmptyView() }

          kpiTile(
            title: lang.text("当日总结", "Summary"),
            value: summaryDisplay.text,
            leadingCheck: summaryDisplay.done,
            accent: summaryDisplay.done
          ) { EmptyView() }
        }

        // Permanent fixed-height (32pt) activity bar: prevents vertical layout shift & flickering
        steadyStatusStrip

        // Bottom actions (single prominent primary CTA + neutral secondary controls, R=8)
        HStack(spacing: 8) {
          Button {
            journal.openSelectedMarkdown()
          } label: {
            HStack(spacing: 4) {
              TablerIcon(glyph: .fileText, size: 13)
              Text(lang.text("打开 Markdown", "Open Markdown"))
            }
          }
          .buttonStyle(VibeButtonStyle(prominent: true, height: 28))

          Button {
            journal.openSelectedFolder()
          } label: {
            HStack(spacing: 4) {
              TablerIcon(glyph: .folder, size: 13)
              Text(lang.text("文件夹", "Folder"))
            }
          }
          .buttonStyle(VibeButtonStyle(height: 28))

          Button {
            journal.summarizeSelectedDay(forceRetranscribe: false)
          } label: {
            HStack(spacing: 4) {
              TablerIcon(glyph: .wand, size: 13)
              Text(lang.text("生成总结", "Summarize"))
            }
          }
          .buttonStyle(VibeButtonStyle(height: 28))
          .disabled(journal.isProcessing)

          Button {
            journal.summarizeSelectedDay(forceRetranscribe: true)
          } label: {
            Text(lang.text("重跑转录", "Retranscribe"))
          }
          .buttonStyle(VibeButtonStyle(height: 28))
          .disabled(journal.isProcessing)

          Spacer(minLength: 4)

          Button {
            journal.scanMountedTransmitter(manual: true)
          } label: {
            HStack(spacing: 4) {
              TablerIcon(glyph: .usb, size: 13)
              Text(lang.text("扫描内录", "Scan TX"))
            }
          }
          .buttonStyle(VibeButtonStyle(height: 28))
          .disabled(journal.isProcessing)
        }
      }
      .padding(Studio.cardPadding)
    }
    }
  }

  // MARK: - Section 2: System Audio Speech Capture

  private var systemAudioSection: some View {
    let enabled = journal.config.captureSystemAudio
    let sysError = journal.systemAudioError
    let capturing = journal.isCapturingSystemAudio

    return VStack(alignment: .leading, spacing: Studio.sectionHeaderGap) {
      SectionHeading(title: lang.text("电脑音频", "System Audio"))

      GroupedCard {
        VStack(spacing: 0) {
          HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
              Text(lang.text("同时录制电脑音频", "Record System Audio"))
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Studio.white)
                .lineLimit(1)
              Text(
                lang.text(
                  "会议 / 通话 / 视频人声 · 耳机与扬声器通用 · 自动过滤音乐",
                  "Meetings, calls & videos · headphones or speakers · music filtered")
              )
              .font(.system(size: 11))
              .foregroundStyle(Studio.tertiary)
              .lineLimit(1)
              .truncationMode(.tail)
            }

            Spacer(minLength: 8)

            if enabled {
              if sysError != nil {
                StatusPill(text: lang.text("需系统音频权限", "Needs Access"), tone: .amber)
                Button(lang.text("系统设置…", "Settings…")) {
                  journal.openSystemAudioPrivacySettings()
                }
                .buttonStyle(VibeButtonStyle(height: 24))
              } else if !journal.config.enabled {
                StatusPill(
                  text: lang.text("需开启每日录音", "Enable Journal"),
                  tone: .muted, filledDot: false)
              } else if capturing {
                if journal.systemAudioState == .receivingAudio || model.preview {
                  SystemAudioMiniBars(
                    level: model.preview ? 0.45 : journal.systemAudioLevel,
                    active: capturing || model.preview)
                }
                StatusPill(
                  text: journal.systemAudioVoiceActive
                    ? lang.text("人声捕获中", "Speech")
                    : lang.text("监听中", "Listening"),
                  tone: .violet,
                  filledDot: true)
              }
            }

            Toggle(
              lang.text("同时录制电脑音频", "Record System Audio"),
              isOn: Binding(
                get: { journal.config.captureSystemAudio },
                set: { journal.setCaptureSystemAudio($0) })
            )
            .toggleStyle(.switch)
            .labelsHidden()
            .controlSize(.small)
            .accessibilityIdentifier("daily.systemAudio")
          }
          .padding(.horizontal, Studio.cardPadding)
          .frame(height: Studio.rowHeightSubtitle)

          if enabled {
            FormDivider()
            HStack(spacing: 12) {
              VStack(alignment: .leading, spacing: 4) {
                Text(lang.text("自动排除音乐软件", "Exclude Music Players"))
                  .font(.system(size: 13, weight: .medium))
                  .foregroundStyle(Studio.white)
                  .lineLimit(1)
                Text(excludedMusicSubtitle)
                  .font(.system(size: 11))
                  .foregroundStyle(
                    journal.config.excludeMusicApps && !journal.excludedMusicApps.isEmpty
                      ? Studio.secondary : Studio.tertiary)
                  .lineLimit(1)
                  .truncationMode(.tail)
              }
              Spacer(minLength: 8)
              Toggle(
                lang.text("自动排除音乐软件", "Exclude Music Players"),
                isOn: Binding(
                  get: { journal.config.excludeMusicApps },
                  set: { journal.setExcludeMusicApps($0) })
              )
              .toggleStyle(.switch)
              .labelsHidden()
              .controlSize(.small)
              .accessibilityIdentifier("daily.excludeMusicApps")
            }
            .padding(.horizontal, Studio.cardPadding)
            .frame(height: Studio.rowHeightSubtitle)
          }

          if let sysError, enabled {
            FormDivider()
            HStack(spacing: 8) {
              TablerIcon(glyph: .alertTriangle, size: 12.5)
                .foregroundStyle(Studio.amber)
              Text(sysError)
                .font(.system(size: 11))
                .foregroundStyle(Studio.amberText)
                .lineLimit(2)
              Spacer(minLength: 0)
            }
            .padding(.horizontal, Studio.cardPadding)
            .padding(.vertical, 8)
            .background(Studio.amberSoft.opacity(0.65))
          }
        }
      }
    }
  }

  private var excludedMusicSubtitle: String {
    if journal.config.excludeMusicApps, !journal.excludedMusicApps.isEmpty {
      let sep = lang == .chinese ? "、" : ", "
      let names = journal.excludedMusicApps
        .map { lang == .chinese ? $0.nameZH : $0.nameEN }
        .joined(separator: sep)
      return lang.text("已自动屏蔽：\(names)", "Actively muted: \(names)")
    }
    return lang.text(
      "QQ 音乐、Spotify、Apple Music、网易云等 · 外放时自动抵消回声",
      "QQ Music, Spotify, Apple Music, NetEase, etc. · loudspeaker echo cancelled")
  }

  private var steadyStatusStrip: some View {
    let hasError = journal.lastError != nil
    let isActive = journal.pipelinePhase != .idle
    let hasNotice = !hasError && !isActive && journal.noticeMessage != nil

    let bg: Color =
      hasError
      ? Studio.amberSoft
      : isActive
        ? Studio.accentSoft
        : hasNotice ? Studio.greenSoft : Studio.inset
    let border: Color =
      hasError
      ? Studio.amberBorder
      : isActive
        ? Studio.accentBorder
        : hasNotice ? Studio.greenBorder : Studio.insetBorder
    let textColor: Color =
      hasError
      ? Studio.amberText
      : isActive
        ? Studio.white
        : hasNotice ? Studio.green : Studio.secondary

    let message: String = {
      if let err = journal.lastError { return err }
      if isActive {
        if !journal.statusDetail.isEmpty { return journal.statusDetail }
        switch journal.pipelinePhase {
        case .transcribing:
          return lang.text("正在转录语音片段…", "Transcribing speech clip…")
        case .diarizing:
          return lang.text("正在本机识别说话人…", "Identifying speakers locally…")
        case .importing:
          return lang.text("正在导入发射器内录…", "Importing transmitter recording…")
        case .summarizing:
          return lang.text("正在生成今日总结…", "Generating daily summary…")
        case .idle:
          break
        }
      }
      if let notice = journal.noticeMessage { return notice }
      if journal.isCapturingMic && journal.isCapturingSystemAudio {
        return lang.text(
          "麦克风与电脑音频双通道监听中，自动过滤音乐并分段转录",
          "Dual-channel listening (Mic + System Audio) — music filtered")
      }
      if journal.isCapturingSystemAudio {
        return lang.text(
          "电脑音频人声监听中（仅限系统音频），停顿后自动分段转录",
          "Listening to system audio speech — auto-transcribing after pauses")
      }
      if journal.isCapturing {
        return lang.text(
          "人声监听中，说话停顿后自动分段转录并写入今日记录",
          "Listening for speech — auto-transcribing after natural pauses")
      }
      if journal.config.enabled {
        return lang.text(
          "已开启自动每日录音，连接发射器或开启电脑音频即可开始录制",
          "Daily recording ready — starts on TX connect or System Audio toggle")
      }
      return lang.text(
        "开启右上角开关后，连上发射器即可自动录音并生成每日 Markdown",
        "Enable the top-right switch to auto-record and build a daily Markdown journal")
    }()

    return HStack(spacing: 8) {
      if hasError {
        TablerIcon(glyph: .alertTriangle, size: 13)
          .foregroundStyle(Studio.amber)
      } else if isActive {
        ProgressView()
          .controlSize(.mini)
          .scaleEffect(0.85)
          .frame(width: 14, height: 14)
      } else if hasNotice {
        TablerIcon(glyph: .check, size: 13, strokeWidth: 2.2)
          .foregroundStyle(Studio.green)
      } else {
        TablerIcon(glyph: .waveform, size: 13)
          .foregroundStyle(Studio.tertiary)
      }

      Text(message)
        .font(.system(size: 11.5, weight: isActive || hasError ? .medium : .regular))
        .foregroundStyle(textColor)
        .lineLimit(1)
        .truncationMode(.tail)

      Spacer(minLength: 8)

      if hasError {
        Button {
          journal.dismissError()
        } label: {
          Text(lang.text("忽略", "Dismiss"))
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(Studio.amberText)
        }
        .buttonStyle(.plain)
      } else {
        Text(verbatim: activeEngineBadge)
          .font(.system(size: 10.5))
          .foregroundStyle(isActive ? Studio.blue : Studio.tertiary)
          .lineLimit(1)
      }
    }
    .padding(.horizontal, 12)
    .frame(height: 32)
    .background(bg, in: RoundedRectangle(cornerRadius: Studio.Radius.control, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: Studio.Radius.control, style: .continuous)
        .strokeBorder(border, lineWidth: 1))
    .animation(reduced ? nil : .easeOut(duration: 0.18), value: journal.pipelinePhase)
  }

  private func kpiTile<Footer: View>(
    title: String,
    value: String,
    trailingNote: String? = nil,
    leadingCheck: Bool = false,
    accent: Bool,
    highlighted: Bool = false,
    @ViewBuilder footer: () -> Footer
  ) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(title)
        .font(.system(size: 11))
        .foregroundStyle(Studio.secondary)
        .lineLimit(1)
      HStack(alignment: .firstTextBaseline, spacing: 4) {
        if leadingCheck {
          TablerIcon(glyph: .check, size: 12, strokeWidth: 2.2)
            .foregroundStyle(Studio.green)
        }
        Text(value)
          .font(.system(size: 13.5, weight: .semibold))
          .monospacedDigit()
          .foregroundStyle(accent ? Studio.green : Studio.white)
          .lineLimit(1)
        Spacer(minLength: 0)
        if let trailingNote {
          Text(trailingNote)
            .font(.system(size: 10))
            .monospacedDigit()
            .foregroundStyle(Studio.tertiary)
            .lineLimit(1)
        }
      }
      footer()
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 8)
    .frame(maxWidth: .infinity, minHeight: 56, alignment: .topLeading)
    .background(
      Studio.inset,
      in: RoundedRectangle(cornerRadius: Studio.Radius.tile, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: Studio.Radius.tile, style: .continuous)
        .strokeBorder(
          highlighted ? Color(red: 0.255, green: 0.267, blue: 0.310) : Studio.insetBorder,
          lineWidth: 1))
    .animation(reduced ? nil : .easeOut(duration: 0.12), value: highlighted)
  }

  // MARK: - Section 1: Timeline (Top Primary Surface + Inline Playback + Voiceprint Naming)

  private var timelineSection: some View {
    let ordered = manifest.segments
      .filter { !$0.fullText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
      .reversed()
    let items = Array(ordered)
    let isScrollable = items.count > 5 || expandedSegmentID != nil
    let listHeight: CGFloat =
      isScrollable
      ? 264
      : CGFloat(items.count) * 44 + CGFloat(max(0, items.count - 1))

    return VStack(alignment: .leading, spacing: Studio.sectionHeaderGap) {
      SectionHeading(
        title: lang.text("时间线", "Timeline"),
        trailing: items.isEmpty ? manifest.dayKey : lang.text("\(items.count) 段", "\(items.count)"),
        monospacedTrailing: items.isEmpty)

      GroupedCard {
        if items.isEmpty {
          HStack(spacing: 8) {
            TablerIcon(glyph: .waveform, size: 15)
              .foregroundStyle(Studio.tertiary)
            Text(
              journal.isViewingToday
                ? lang.text(
                  "当日还没有转录内容 — 连上发射器说话或导入内录后自动显示",
                  "No transcripts yet — speak with a transmitter or import internal audio")
                : lang.text(
                  "\(manifest.dayKey) 暂无转录记录",
                  "No transcripts recorded on \(manifest.dayKey)")
            )
            .font(.system(size: 12.5))
            .foregroundStyle(Studio.secondary)
            Spacer()
          }
          .padding(.horizontal, Studio.cardPadding)
          .frame(height: Studio.rowHeightSubtitle)
        } else {
          ZStack(alignment: .bottom) {
            ScrollView(.vertical, showsIndicators: true) {
              LazyVStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.id) { idx, seg in
                  timelineRow(seg, showsDivider: idx < items.count - 1)
                }
              }
            }
            .scrollIndicators(.visible)
            .frame(height: listHeight)
            .clipShape(RoundedRectangle(cornerRadius: Studio.Radius.card, style: .continuous))

            if items.count > 5 {
              LinearGradient(
                colors: [Studio.groupFill.opacity(0), Studio.groupFill.opacity(0.92)],
                startPoint: .top, endPoint: .bottom
              )
              .frame(height: 24)
              .allowsHitTesting(false)
              .clipShape(
                UnevenRoundedRectangle(
                  bottomLeadingRadius: Studio.Radius.card,
                  bottomTrailingRadius: Studio.Radius.card,
                  style: .continuous))
            }
          }
        }
      }
    }
  }

  private func timelineRow(_ seg: DailySegment, showsDivider: Bool) -> some View {
    let isHovered = hoveredSegmentID == seg.id
    let isExpanded = expandedSegmentID == seg.id
    let isPlaying = player.isPlayingSegment(seg.id)
    let isLoaded = player.isLoadedSegment(seg.id)
    let canPlay = hasMergedAudioForDay && seg.mergedDuration > 0.05 && !model.preview
    let fullText = segmentFullText(seg)
    let turns = seg.speakerTurns

    return VStack(alignment: .leading, spacing: 0) {
      ZStack(alignment: .bottomLeading) {
        HStack(spacing: 8) {
          Button {
            player.togglePlay(segment: seg, mergedAudioURL: journal.selectedMergedAudioURL)
          } label: {
            ZStack {
              Circle()
                .fill(isPlaying || isLoaded ? Studio.accentSoft : Studio.inset)
                .overlay(
                  Circle().strokeBorder(
                    isPlaying || isLoaded ? Studio.accentBorder : Studio.insetBorder, lineWidth: 1))
              TablerIcon(
                glyph: isPlaying ? .playerPause : .playerPlay,
                size: 10, strokeWidth: 2.0)
                .foregroundStyle(
                  isPlaying || isLoaded
                    ? Studio.blue
                    : (canPlay || model.preview ? Studio.secondary : Studio.disabled))
                .offset(x: isPlaying ? 0 : 0.5)
            }
            .frame(width: 24, height: 24)
            .contentShape(Circle())
          }
          .buttonStyle(PressScaleButtonStyle())
          .disabled(!canPlay)
          .help(
            isPlaying
              ? lang.text("暂停播放", "Pause clip")
              : lang.text("播放该片段录音", "Play audio clip"))

          Text(verbatim: Self.timeFormatter.string(from: seg.startDate))
            .font(.system(size: 12, design: .monospaced))
            .monospacedDigit()
            .foregroundStyle(Studio.secondary)
            .frame(width: 42, alignment: .leading)

          InlineTag(
            text: seg.source.shortTag(lang),
            tone: seg.source == .live ? .blue : (seg.source == .systemAudio ? .violet : .amber))

          if seg.hasSpeakers {
            SpeakerAvatarStack(
              speakers: seg.orderedSpeakers,
              profiles: journal.voiceprintProfiles,
              language: lang)
          }

          Text(fullText)
            .font(.system(size: 12.5))
            .foregroundStyle(Studio.white)
            .lineLimit(1)
            .truncationMode(.tail)

          Spacer(minLength: 8)

          Text(
            isLoaded
              ? "\(Self.formatClock(player.currentTime)) / \(Self.formatClock(player.duration))"
              : Self.formatDuration(seg.voicedDuration)
          )
          .font(.system(size: 11, design: .monospaced))
          .monospacedDigit()
          .foregroundStyle(isPlaying ? Studio.blue : Studio.tertiary)
        }
        .padding(.horizontal, Studio.cardPadding)
        .frame(height: 44)
        .contentShape(Rectangle())
        .onTapGesture {
          expandedSegmentID = isExpanded ? nil : seg.id
        }

        if isLoaded && !isExpanded {
          GeometryReader { geo in
            Rectangle()
              .fill(Studio.accent)
              .frame(width: max(4, geo.size.width * CGFloat(player.progress)), height: 2)
          }
          .frame(height: 2)
          .allowsHitTesting(false)
        }
      }

      if isExpanded {
        VStack(alignment: .leading, spacing: 8) {
          if isLoaded {
            expandedPlaybackBar(for: seg)
          }

          if seg.hasSpeakers && !turns.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
              ForEach(turns) { turn in
                speakerTurnBlock(turn, segment: seg)
              }
            }
          } else {
            Text(fullText)
              .font(.system(size: 12.5))
              .lineSpacing(3.5)
              .foregroundStyle(Studio.white)
              .textSelection(.enabled)
              .fixedSize(horizontal: false, vertical: true)
          }

          HStack(spacing: 8) {
            Text(verbatim: timeRangeLabel(for: seg))
              .font(.system(size: 11, design: .monospaced))
              .monospacedDigit()
              .foregroundStyle(Studio.tertiary)
            if seg.hasSpeakers {
              Text(
                lang.text(
                  "点击说话人标签可记住音色命名",
                  "Click a speaker badge to name & learn voice")
              )
              .font(.system(size: 11))
              .foregroundStyle(Studio.tertiary)
              .lineLimit(1)
            }
            if let detail = seg.sourceDetail {
              Text(verbatim: detail)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(Studio.tertiary)
                .lineLimit(1)
                .truncationMode(.middle)
            }
            Spacer()
            Button {
              NSPasteboard.general.clearContents()
              NSPasteboard.general.setString(
                seg.formattedCopyText(language: lang), forType: .string)
              copiedSegmentID = seg.id
              DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
                if copiedSegmentID == seg.id { copiedSegmentID = nil }
              }
            } label: {
              Text(
                copiedSegmentID == seg.id
                  ? lang.text("已复制", "Copied")
                  : lang.text("复制正文", "Copy"))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(copiedSegmentID == seg.id ? Studio.green : Studio.blue)
            }
            .buttonStyle(.plain)
          }
        }
        .padding(.horizontal, Studio.cardPadding)
        .padding(.bottom, 12)
        .padding(.top, 4)
      }

      if showsDivider {
        FormDivider()
      }
    }
    .background(isHovered || isExpanded || isPlaying ? Color.white.opacity(0.04) : Color.clear)
    .onHover { inside in
      if inside {
        hoveredSegmentID = seg.id
      } else if hoveredSegmentID == seg.id {
        hoveredSegmentID = nil
      }
    }
  }

  private func expandedPlaybackBar(for seg: DailySegment) -> some View {
    HStack(spacing: 8) {
      Text(verbatim: Self.formatClock(player.currentTime))
        .font(.system(size: 10.5, design: .monospaced))
        .monospacedDigit()
        .foregroundStyle(Studio.blue)
      GeometryReader { geo in
        ZStack(alignment: .leading) {
          Capsule().fill(Color(white: 0.22))
          Capsule()
            .fill(Studio.accent)
            .frame(width: max(4, geo.size.width * CGFloat(player.progress)))
        }
        .frame(height: 4)
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .gesture(
          DragGesture(minimumDistance: 0)
            .onChanged { value in
              let frac = max(0, min(1, value.location.x / max(1, geo.size.width)))
              player.seek(toFraction: frac)
            })
      }
      .frame(height: 16)
      Text(verbatim: Self.formatClock(player.duration))
        .font(.system(size: 10.5, design: .monospaced))
        .monospacedDigit()
        .foregroundStyle(Studio.tertiary)
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 4)
    .background(
      Studio.inset,
      in: RoundedRectangle(cornerRadius: Studio.Radius.tile, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: Studio.Radius.tile, style: .continuous)
        .strokeBorder(Studio.accentBorder.opacity(0.75), lineWidth: 1))
  }

  private func speakerTurnBlock(_ turn: SpeakerTurn, segment seg: DailySegment) -> some View {
    let idx = turn.speakerOrderIndex ?? 0
    let cIdx = SpeakerIdentity.colorIndex(
      for: turn.rawSpeaker, fallbackIndex: idx, profiles: journal.voiceprintProfiles)
    let palette = SpeakerPalette.forIndex(cIdx)
    let target: SpeakerNamingTarget? = turn.rawSpeaker.map {
      SpeakerNamingTarget(
        segmentID: seg.id, rawSpeaker: $0, orderIndex: idx, source: seg.source)
    }
    let popoverBinding = Binding<Bool>(
      get: { target != nil && namingTurnTarget == target },
      set: { open in
        if open {
          namingTurnTarget = target
        } else if namingTurnTarget == target {
          namingTurnTarget = nil
        }
      })

    return HStack(alignment: .top, spacing: 8) {
      Capsule()
        .fill(turn.speakerOrderIndex != nil ? palette.foreground.opacity(0.85) : Studio.rule)
        .frame(width: 2.5)
        .padding(.vertical, 4)

      VStack(alignment: .leading, spacing: 4) {
        HStack(spacing: 8) {
          if let spkIdx = turn.speakerOrderIndex, let rawSpk = turn.rawSpeaker {
            Button {
              namingTurnTarget = target
            } label: {
              SpeakerPill(
                rawSpeaker: rawSpk,
                orderIndex: spkIdx,
                source: seg.source,
                profiles: journal.voiceprintProfiles,
                language: lang,
                interactive: true)
            }
            .buttonStyle(.plain)
            .help(lang.text("点击命名或校准说话人声纹", "Click to name or calibrate speaker voiceprint"))
            .popover(isPresented: popoverBinding, arrowEdge: .top) {
              let customName = SpeakerIdentity.customName(for: rawSpk)
              SpeakerNamingPopover(
                currentNamedSpeaker: customName,
                isManuallyConfirmed: seg.isSpeakerManuallyConfirmed(rawSpk),
                profiles: journal.voiceprintProfiles,
                language: lang,
                onCommit: { newName in
                  journal.assignSpeakerName(
                    newName, toRawSpeaker: rawSpk, inSegment: seg.id, dayKey: manifest.dayKey)
                  namingTurnTarget = nil
                },
                onConfirm: {
                  if let customName {
                    journal.confirmSpeakerLabel(
                      customName, inSegment: seg.id, dayKey: manifest.dayKey)
                  }
                  namingTurnTarget = nil
                },
                onReject: {
                  journal.rejectSpeakerLabel(
                    rawSpk, inSegment: seg.id, dayKey: manifest.dayKey)
                  namingTurnTarget = nil
                })
            }
          }
          Text(verbatim: Self.fullTimeFormatter.string(from: turn.startDate))
            .font(.system(size: 10.5, design: .monospaced))
            .monospacedDigit()
            .foregroundStyle(Studio.tertiary)
        }
        Text(turn.text)
          .font(.system(size: 12.5))
          .lineSpacing(3.5)
          .foregroundStyle(Studio.white)
          .textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 8)
    .background(
      Studio.inset,
      in: RoundedRectangle(cornerRadius: Studio.Radius.tile, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: Studio.Radius.tile, style: .continuous)
        .strokeBorder(Studio.insetBorder, lineWidth: 1))
  }

  private func timeRangeLabel(for seg: DailySegment) -> String {
    "\(Self.timeFormatter.string(from: seg.startDate)) – \(Self.timeFormatter.string(from: seg.endDate))"
  }

  private func segmentFullText(_ seg: DailySegment) -> String {
    seg.fullText.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  // MARK: - Card 3: Storage & Automation

  private var storageSection: some View {
    VStack(alignment: .leading, spacing: Studio.sectionHeaderGap) {
      SectionHeading(title: lang.text("存储与自动化", "Storage & Automation"))
      GroupedCard {
        FormRow(title: lang.text("保存目录", "Storage Folder"), showsDivider: true) {
          Text(verbatim: journal.config.displayStoragePath)
            .font(.system(size: 12, design: .monospaced))
            .foregroundStyle(Studio.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
          Button(lang.text("更改…", "Change…")) { pickStorageDirectory() }
            .buttonStyle(VibeButtonStyle(height: 26))
        }

        FormRow(
          title: lang.text("自动导入发射器内录", "Auto-Import Transmitter Audio"),
          showsDivider: true
        ) {
          Button {
            pickInternalImportDirectory()
          } label: {
            HStack(spacing: 4) {
              TablerIcon(glyph: .download, size: 12)
              Text(lang.text("导入…", "Import…"))
            }
          }
          .buttonStyle(VibeButtonStyle(height: 26))
          .disabled(journal.isProcessing)

          Toggle(
            lang.text("自动导入发射器内录", "Auto-Import"),
            isOn: Binding(
              get: { journal.config.autoImportInternal },
              set: { val in journal.updateConfig { $0.autoImportInternal = val } })
          )
          .toggleStyle(.switch)
          .labelsHidden()
          .controlSize(.small)
        }

        FormRow(
          title: lang.text("断开或导入后自动总结", "Auto-Summarize on Disconnect / Import"),
          showsDivider: false
        ) {
          Toggle(
            lang.text("自动总结", "Auto-Summarize"),
            isOn: Binding(
              get: { journal.config.autoSummarize },
              set: { val in journal.updateConfig { $0.autoSummarize = val } })
          )
          .toggleStyle(.switch)
          .labelsHidden()
          .controlSize(.small)
        }
      }
    }
  }

  private func pickStorageDirectory() {
    let panel = NSOpenPanel()
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.canCreateDirectories = true
    panel.allowsMultipleSelection = false
    panel.directoryURL = journal.config.storageURL
    if panel.runModal() == .OK, let url = panel.url {
      journal.updateConfig { $0.storagePath = url.path }
    }
  }

  private func pickInternalImportDirectory() {
    let panel = NSOpenPanel()
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.allowsMultipleSelection = false
    panel.prompt = lang.text("导入录音", "Import")
    if panel.runModal() == .OK, let url = panel.url {
      journal.importFromDirectory(url)
    }
  }

  private static let timeFormatter: DateFormatter = {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "HH:mm"
    return f
  }()

  private static let fullTimeFormatter: DateFormatter = {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "HH:mm:ss"
    return f
  }()

  private static func formatDuration(_ seconds: Double) -> String {
    let total = max(0, Int(seconds.rounded()))
    let h = total / 3600
    let m = (total % 3600) / 60
    let s = total % 60
    if h > 0 { return "\(h)h \(m)m" }
    if m > 0 { return "\(m)m \(s)s" }
    return "\(s)s"
  }

  private static func formatClock(_ seconds: Double) -> String {
    let total = max(0, Int(seconds.rounded(.down)))
    let m = total / 60
    let s = total % 60
    return String(format: "%d:%02d", m, s)
  }
}

/// Compact popover anchored to any timeline `SpeakerPill` for naming, confirming, or correcting
/// a speaker — feeding every explicit user action back into the continuous calibration engine.
private struct SpeakerNamingPopover: View {
  let currentNamedSpeaker: String?
  let isManuallyConfirmed: Bool
  let profiles: [VoiceprintProfile]
  let language: AppLanguage
  let onCommit: (String) -> Void
  let onConfirm: () -> Void
  let onReject: () -> Void

  @State private var nameInput: String = ""

  private var otherProfiles: [VoiceprintProfile] {
    guard let current = currentNamedSpeaker else { return profiles }
    return profiles.filter { $0.name.caseInsensitiveCompare(current) != .orderedSame }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 8) {
        Text(
          currentNamedSpeaker.map {
            language.text("校准说话人「\($0)」", "Calibrate \"\($0)\"")
          } ?? language.text("设置说话人并记住音色", "Name Speaker & Save Voiceprint")
        )
        .font(.system(size: 12.5, weight: .semibold))
        .foregroundStyle(Studio.white)
        .lineLimit(1)
        Spacer(minLength: 0)
        if currentNamedSpeaker != nil && isManuallyConfirmed {
          Text(language.text("已确认", "Confirmed"))
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(Studio.green)
        }
      }

      HStack(spacing: 8) {
        SingleLineTextField(
          placeholder: currentNamedSpeaker != nil
            ? language.text("输入正确名字以纠正…", "Enter correct name…")
            : language.text("输入名字，如 我 / 张三", "Name, e.g. Me / Alex"),
          text: $nameInput,
          width: 180,
          autoFocus: true,
          onSubmit: submit)
        Button(language.text("保存", "Save"), action: submit)
          .buttonStyle(VibeButtonStyle(prominent: true, height: 28))
          .disabled(nameInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }

      if !otherProfiles.isEmpty {
        VStack(alignment: .leading, spacing: 8) {
          Text(
            currentNamedSpeaker != nil
              ? language.text("改为其他已有声纹", "Switch to another voiceprint")
              : language.text("或选择已有声纹", "Or match existing voiceprint")
          )
          .font(.system(size: 11))
          .foregroundStyle(Studio.tertiary)
          ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
              ForEach(otherProfiles) { profile in
                let p = SpeakerPalette.forIndex(profile.colorIndex)
                Button {
                  onCommit(profile.name)
                } label: {
                  HStack(spacing: 4) {
                    Circle()
                      .fill(p.foreground)
                      .frame(width: 6, height: 6)
                    Text(profile.name)
                      .font(.system(size: 11.5, weight: .medium))
                      .foregroundStyle(p.foreground)
                      .lineLimit(1)
                  }
                  .padding(.horizontal, 8)
                  .frame(height: 24)
                  .background(p.background, in: Capsule())
                  .overlay(Capsule().strokeBorder(p.border, lineWidth: 1))
                }
                .buttonStyle(PressScaleButtonStyle())
              }
            }
          }
        }
      }

      if let current = currentNamedSpeaker {
        HStack(spacing: 8) {
          if !isManuallyConfirmed {
            Button {
              onConfirm()
            } label: {
              HStack(spacing: 4) {
                TablerIcon(glyph: .check, size: 11.5, strokeWidth: 2.2)
                Text(language.text("确认是「\(current)」", "Confirm \(current)"))
                  .lineLimit(1)
              }
              .foregroundStyle(Studio.green)
            }
            .buttonStyle(VibeButtonStyle(height: 24))
          }

          Button {
            onReject()
          } label: {
            Text(language.text("不是「\(current)」", "Not \(current)"))
              .foregroundStyle(Studio.amberText)
              .lineLimit(1)
          }
          .buttonStyle(VibeButtonStyle(height: 24))
          .help(
            language.text(
              "标记为误判并重置为未命名，同时避免后续把该声音识别为「\(current)」",
              "Record negative feedback and unlabel so this voice stops matching \(current)"))
          Spacer(minLength: 0)
        }
      }

      Text(
        currentNamedSpeaker != nil
          ? language.text(
            "每次确认或纠正都会持续校准声纹边界，并同步修正相似片段",
            "Every confirmation or correction refines voiceprint accuracy across history")
          : language.text(
            "保存后会记住该说话人音色，后续录音自动复用并持续校准",
            "Saves this voiceprint so future recordings reuse this name and keep improving")
      )
      .font(.system(size: 11))
      .foregroundStyle(Studio.tertiary)
      .fixedSize(horizontal: false, vertical: true)
    }
    .padding(16)
    .frame(width: 280)
    .background(Studio.groupFill)
  }

  private func submit() {
    let clean = VoiceprintStore.cleanName(nameInput)
    guard !clean.isEmpty else { return }
    onCommit(clean)
  }
}

/// Compact 6-bar violet level meter for active system audio channel.
private struct SystemAudioMiniBars: View {
  let level: Float
  let active: Bool
  private let shape: [CGFloat] = [5, 9, 13, 10, 7, 5]

  var body: some View {
    let litCount = active ? min(shape.count, max(1, Int((Double(level) * 6.5).rounded()))) : 0
    HStack(spacing: 4) {
      ForEach(shape.indices, id: \.self) { i in
        let isLit = i < litCount
        Capsule()
          .fill(isLit ? Studio.violet : Color(white: 0.25))
          .frame(width: 2.5, height: isLit ? shape[i] : 4)
      }
    }
    .frame(height: 16)
  }
}

/// 18-bar compact live audio level meter.
private struct LiveWaveformBars: View {
  let level: Float
  let active: Bool
  private let shape: [CGFloat] = [4, 7, 11, 14, 10, 16, 12, 8, 13, 16, 11, 7, 9, 5, 4, 4, 4, 4]

  var body: some View {
    let litCount = active ? min(shape.count, max(2, Int((Double(level) * 16.0).rounded()))) : 0
    HStack(spacing: 4) {
      ForEach(shape.indices, id: \.self) { i in
        let isLit = i < litCount
        let color = i >= 11 ? Studio.amber : Studio.green
        Capsule()
          .fill(isLit ? color : Color(white: 0.23))
          .frame(width: 3.5, height: isLit ? shape[i] : 4)
      }
    }
    .frame(height: 16)
  }
}
