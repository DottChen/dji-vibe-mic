import AVFoundation
import AppKit
import Combine
import Foundation

nonisolated enum DailyPipelinePhase: Equatable, Sendable {
  case idle
  case transcribing
  case diarizing
  case importing
  case summarizing

  func badgeTitle(_ lang: AppLanguage) -> String {
    switch self {
    case .idle: lang.text("转录就绪", "Ready")
    case .transcribing: lang.text("转录中", "Transcribing")
    case .diarizing: lang.text("识别说话人", "Diarizing")
    case .importing: lang.text("导入中", "Importing")
    case .summarizing: lang.text("总结中", "Summarizing")
    }
  }
}

/// Serializes all disk, audio merging, transcription, and summarization jobs so live chunks,
/// transmitter disconnects, and USB mass-storage imports never race on the same day's files.
actor DailyPipelineActor {
  struct ProgressUpdate: Sendable {
    let phase: DailyPipelinePhase
    let status: String
    let dayKey: String
    let manifest: DailyManifest?
    let error: String?
  }

  func recordRawLiveSeconds(
    _ seconds: Double, dayKey: String, root: URL, language: AppLanguage
  ) -> DailyManifest {
    var manifest = DailyStorage.loadManifest(root: root, dayKey: dayKey)
    manifest.totalLiveRawSeconds += seconds
    try? DailyStorage.saveManifest(manifest, root: root)
    return manifest
  }

  func recordRawSystemSeconds(
    _ seconds: Double, dayKey: String, root: URL, language: AppLanguage
  ) -> DailyManifest {
    var manifest = DailyStorage.loadManifest(root: root, dayKey: dayKey)
    manifest.totalSystemRawSeconds += seconds
    try? DailyStorage.saveManifest(manifest, root: root)
    return manifest
  }

  func ingestLiveChunk(
    _ chunk: CompletedLiveChunk,
    source: RecordingSource = .live,
    config: DailyConfig,
    language: AppLanguage,
    report: @escaping @Sendable (ProgressUpdate) -> Void
  ) async -> DailyManifest {
    let root = config.storageURL
    let dayKey = DailyStorage.dayKey(for: chunk.startDate)
    let workDir = DailyStorage.workDirectory(root: root, dayKey: dayKey)
    defer { try? FileManager.default.removeItem(at: chunk.url) }

    let isSystem = source == .systemAudio
    let clipPrefix = isSystem ? "sys" : "live"
    let baseStatus = isSystem
      ? language.text("正在转录电脑音频人声…", "Transcribing system audio speech…")
      : language.text("正在转录实时语音…", "Transcribing live speech…")

    var manifest = DailyStorage.loadManifest(root: root, dayKey: dayKey)
    do {
      report(
        ProgressUpdate(
          phase: .transcribing,
          status: baseStatus,
          dayKey: dayKey, manifest: nil, error: nil))
      let (clips, _) = try VoiceTrimmer.trimToSpeechClips(
        inputURL: chunk.url,
        fileStartDate: chunk.startDate,
        outputDirectory: workDir,
        prefix: clipPrefix,
        profile: isSystem ? .systemAudio : .liveMic)
      guard !clips.isEmpty else {
        report(ProgressUpdate(phase: .idle, status: "", dayKey: dayKey, manifest: nil, error: nil))
        return manifest
      }

      var pending: [DailyAudioMerger.PendingClip] = []
      var echoPrunedDelta = 0
      for (idx, clip) in clips.enumerated() {
        let label =
          clips.count > 1
          ? (isSystem
            ? language.text(
              "正在转录电脑音频人声 (\(idx + 1)/\(clips.count))…",
              "Transcribing system audio speech (\(idx + 1)/\(clips.count))…")
            : language.text(
              "正在转录实时语音 (\(idx + 1)/\(clips.count))…",
              "Transcribing live speech (\(idx + 1)/\(clips.count))…"))
          : baseStatus
        report(
          ProgressUpdate(
            phase: .transcribing, status: label,
            dayKey: dayKey, manifest: nil, error: nil))
        var lines: [TranscriptLine]?
        var txErr: String?
        do {
          lines = try await SpeechTranscriptionService.transcribe(
            audioURL: clip.clipURL, segmentStart: clip.startDate, config: config
          ) { msg in
            report(
              ProgressUpdate(
                phase: .transcribing, status: msg, dayKey: dayKey, manifest: nil, error: nil))
          }
        } catch {
          txErr = error.localizedDescription
        }
        // Layer 2 echo dedup (Case 1: incoming live mic segment arrives after systemAudio).
        if source == .live, let currentLines = lines, !currentLines.isEmpty {
          let latestManifest = DailyStorage.loadManifest(root: root, dayKey: dayKey)
          let pruned = TranscriptEchoDeduplicator.pruneEchoedLines(
            from: currentLines,
            liveStart: clip.startDate,
            liveEnd: clip.endDate,
            systemSegments: latestManifest.segments)
          if pruned.allDropped {
            echoPrunedDelta += 1
            try? FileManager.default.removeItem(at: clip.clipURL)
            continue
          } else if pruned.droppedLineCount > 0 {
            lines = pruned.keptLines
            echoPrunedDelta += 1
          }
        }

        let segment = DailySegment(
          id: UUID().uuidString,
          source: source,
          sourceDetail: nil,
          startDate: clip.startDate,
          endDate: clip.endDate,
          rawDuration: clip.rawDuration,
          voicedDuration: clip.voicedDuration,
          mergedOffset: 0,
          mergedDuration: clip.voicedDuration,
          transcript: lines,
          transcriptError: txErr)
        pending.append(.init(segment: segment, clipURL: clip.clipURL))
      }

      // Reload latest manifest before merging so concurrent commits aren't overwritten.
      manifest = DailyStorage.loadManifest(root: root, dayKey: dayKey)
      manifest.skippedEchoCount += echoPrunedDelta

      if !pending.isEmpty {
        let mergedURL = DailyStorage.mergedAudioURL(root: root, dayKey: dayKey)
        manifest.segments = try await DailyAudioMerger.merge(
          existingMergedURL: mergedURL, existingSegments: manifest.segments, newClips: pending)
        for item in pending { try? FileManager.default.removeItem(at: item.clipURL) }

        // Layer 2 echo dedup (Case 2: systemAudio arrives after live mic — retroactively prune).
        if source == .systemAudio {
          _ = TranscriptEchoDeduplicator.retroactivelyPruneManifest(
            &manifest, forNewSystemSegments: pending.map(\.segment))
        }
      }

      try DailyStorage.saveManifest(manifest, root: root)
      _ = try DailyMarkdown.write(manifest, root: root, language: language)
      report(
        ProgressUpdate(phase: .idle, status: "", dayKey: dayKey, manifest: manifest, error: nil))
      return manifest
    } catch {
      report(
        ProgressUpdate(
          phase: .idle, status: "", dayKey: dayKey, manifest: manifest,
          error: error.localizedDescription))
      return manifest
    }
  }

  func importInternalRecordings(
    from sourceURL: URL,
    config: DailyConfig,
    language: AppLanguage,
    report: @escaping @Sendable (ProgressUpdate) -> Void
  ) async -> (importedFiles: Int, affectedDays: [String]) {
    let root = config.storageURL
    let files = InternalRecordingImporter.scanRecordings(in: sourceURL)
    guard !files.isEmpty else { return (0, []) }

    var registry = DailyStorage.loadImportedRegistry(root: root)
    let fresh = files.filter { !registry.fingerprints.contains($0.fingerprint) }
    guard !fresh.isEmpty else { return (0, []) }

    var affectedDays: Set<String> = []
    var importedCount = 0

    for (fileIdx, file) in fresh.enumerated() {
      let dayKey = DailyStorage.dayKey(for: file.startDate)
      let workDir = DailyStorage.workDirectory(root: root, dayKey: dayKey)
      report(
        ProgressUpdate(
          phase: .importing,
          status: language.text(
            "正在导入发射器内录 (\(fileIdx + 1)/\(fresh.count))：\(file.fileName)",
            "Importing transmitter clip (\(fileIdx + 1)/\(fresh.count)): \(file.fileName)"),
          dayKey: dayKey, manifest: nil, error: nil))

      do {
        let (clips, rawDur) = try VoiceTrimmer.trimToSpeechClips(
          inputURL: file.url,
          fileStartDate: file.startDate,
          outputDirectory: workDir,
          prefix: "internal")

        var manifest = DailyStorage.loadManifest(root: root, dayKey: dayKey)
        manifest.totalInternalRawSeconds += rawDur

        var pending: [DailyAudioMerger.PendingClip] = []
        for (idx, clip) in clips.enumerated() {
          if InternalRecordingImporter.overlapsLive(
            start: clip.startDate, end: clip.endDate, liveSegments: manifest.segments)
          {
            manifest.skippedOverlaps.append(
              SkippedInternalSpan(
                fileName: file.fileName,
                startDate: clip.startDate,
                endDate: clip.endDate,
                reason: "overlapped_with_live"))
            try? FileManager.default.removeItem(at: clip.clipURL)
            continue
          }

          report(
            ProgressUpdate(
              phase: .transcribing,
              status: language.text(
                "正在转录发射器内录 (\(idx + 1)/\(clips.count))…",
                "Transcribing internal recording (\(idx + 1)/\(clips.count))…"),
              dayKey: dayKey, manifest: nil, error: nil))
          var lines: [TranscriptLine]?
          var txErr: String?
          do {
            lines = try await SpeechTranscriptionService.transcribe(
              audioURL: clip.clipURL, segmentStart: clip.startDate, config: config
            ) { msg in
              report(
                ProgressUpdate(
                  phase: .transcribing, status: msg, dayKey: dayKey, manifest: nil, error: nil))
            }
          } catch {
            txErr = error.localizedDescription
          }
          let segment = DailySegment(
            id: UUID().uuidString,
            source: .internal,
            sourceDetail: file.fileName,
            startDate: clip.startDate,
            endDate: clip.endDate,
            rawDuration: clip.rawDuration,
            voicedDuration: clip.voicedDuration,
            mergedOffset: 0,
            mergedDuration: clip.voicedDuration,
            transcript: lines,
            transcriptError: txErr)
          pending.append(.init(segment: segment, clipURL: clip.clipURL))
        }

        if !pending.isEmpty {
          let mergedURL = DailyStorage.mergedAudioURL(root: root, dayKey: dayKey)
          manifest.segments = try await DailyAudioMerger.merge(
            existingMergedURL: mergedURL, existingSegments: manifest.segments, newClips: pending)
          for item in pending { try? FileManager.default.removeItem(at: item.clipURL) }
          affectedDays.insert(dayKey)
        }

        try DailyStorage.saveManifest(manifest, root: root)
        _ = try DailyMarkdown.write(manifest, root: root, language: language)
        registry.fingerprints.insert(file.fingerprint)
        try DailyStorage.saveImportedRegistry(registry, root: root)
        importedCount += 1
        report(
          ProgressUpdate(phase: .idle, status: "", dayKey: dayKey, manifest: manifest, error: nil))
      } catch {
        report(
          ProgressUpdate(
            phase: .idle, status: "", dayKey: dayKey, manifest: nil,
            error: error.localizedDescription))
      }
    }

    return (importedCount, affectedDays.sorted())
  }

  /// Transcribes missing (or all, when `forceRetranscribe` is true) segments on disk and reports
  /// incremental manifest updates so Today's Timeline updates live after each segment completes.
  func retranscribeDay(
    dayKey: String,
    forceRetranscribe: Bool,
    config: DailyConfig,
    language: AppLanguage,
    report: @escaping @Sendable (ProgressUpdate) -> Void
  ) async -> DailyManifest {
    let root = config.storageURL
    var manifest = DailyStorage.loadManifest(root: root, dayKey: dayKey)
    let mergedURL = DailyStorage.mergedAudioURL(root: root, dayKey: dayKey)
    let workDir = DailyStorage.workDirectory(root: root, dayKey: dayKey)

    if FileManager.default.fileExists(atPath: mergedURL.path) {
      let indices = manifest.segments.indices.filter { idx in
        forceRetranscribe || manifest.segments[idx].transcript == nil
      }
      if !indices.isEmpty {
        try? DailyStorage.ensureDirectory(workDir)
      }
      var lastErr: String?
      for (pos, idx) in indices.enumerated() {
        let seg = manifest.segments[idx]
        report(
          ProgressUpdate(
            phase: .transcribing,
            status: language.text(
              "正在转录片段 (\(pos + 1)/\(indices.count))…",
              "Transcribing segment (\(pos + 1)/\(indices.count))…"),
            dayKey: dayKey, manifest: nil, error: nil))
        let sliceURL = workDir.appendingPathComponent("slice-\(seg.id).m4a")
        defer { try? FileManager.default.removeItem(at: sliceURL) }
        do {
          try await DailyAudioMerger.extractSegment(
            from: mergedURL, offset: seg.mergedOffset, duration: seg.mergedDuration, to: sliceURL)
          let lines = try await SpeechTranscriptionService.transcribe(
            audioURL: sliceURL, segmentStart: seg.startDate, config: config
          ) { msg in
            report(
              ProgressUpdate(
                phase: .transcribing, status: msg, dayKey: dayKey, manifest: nil, error: nil))
          }
          manifest.segments[idx].transcript = lines
          manifest.segments[idx].transcriptError = nil
        } catch {
          manifest.segments[idx].transcriptError = error.localizedDescription
          lastErr = error.localizedDescription
        }
        try? DailyStorage.saveManifest(manifest, root: root)
        _ = try? DailyMarkdown.write(manifest, root: root, language: language)
        report(
          ProgressUpdate(
            phase: .transcribing,
            status: language.text(
              "已完成转录 (\(pos + 1)/\(indices.count))",
              "Transcribed (\(pos + 1)/\(indices.count))"),
            dayKey: dayKey, manifest: manifest, error: lastErr))
      }
    }
    return manifest
  }

  /// Extracts a segment's slice from the day's merged M4A so on-device CoreML diarization can run
  /// completely off-actor without blocking live transcription.
  func extractSegmentForDiarization(
    dayKey: String,
    segmentID: String,
    root: URL
  ) async -> (sliceURL: URL, lines: [TranscriptLine])? {
    let manifest = DailyStorage.loadManifest(root: root, dayKey: dayKey)
    guard let seg = manifest.segments.first(where: { $0.id == segmentID }),
      let lines = seg.transcript, !lines.isEmpty, !seg.hasSpeakers
    else { return nil }
    let mergedURL = DailyStorage.mergedAudioURL(root: root, dayKey: dayKey)
    guard FileManager.default.fileExists(atPath: mergedURL.path), seg.mergedDuration >= 0.35 else {
      return nil
    }
    let workDir = DailyStorage.workDirectory(root: root, dayKey: dayKey)
    try? DailyStorage.ensureDirectory(workDir)
    let sliceURL = workDir.appendingPathComponent("diarize-\(seg.id)-\(UUID().uuidString).m4a")
    do {
      try await DailyAudioMerger.extractSegment(
        from: mergedURL, offset: seg.mergedOffset, duration: seg.mergedDuration, to: sliceURL)
      return (sliceURL, lines)
    } catch {
      try? FileManager.default.removeItem(at: sliceURL)
      return nil
    }
  }

  /// Atomically commits asynchronously computed speaker tags onto the latest manifest on disk.
  func commitDiarizedLines(
    dayKey: String,
    segmentID: String,
    lines: [TranscriptLine],
    root: URL,
    language: AppLanguage,
    report: @escaping @Sendable (ProgressUpdate) -> Void
  ) -> DailyManifest {
    var manifest = DailyStorage.loadManifest(root: root, dayKey: dayKey)
    if let idx = manifest.segments.firstIndex(where: { $0.id == segmentID }) {
      manifest.segments[idx].transcript = lines
      try? DailyStorage.saveManifest(manifest, root: root)
      _ = try? DailyMarkdown.write(manifest, root: root, language: language)
    }
    report(ProgressUpdate(phase: .idle, status: "", dayKey: dayKey, manifest: manifest, error: nil))
    return manifest
  }

  /// Quick non-blocking check inside the actor returning a snapshot ready for off-actor LLM summary.
  func prepareSummarySnapshot(
    dayKey: String,
    forceSummarize: Bool,
    config: DailyConfig
  ) -> DailyManifest? {
    let manifest = DailyStorage.loadManifest(root: config.storageURL, dayKey: dayKey)
    let shouldSummarize =
      config.summaryProvider != .none
      && manifest.hasTranscriptText
      && (forceSummarize || manifest.needsSummaryRefresh)
    return shouldSummarize ? manifest : nil
  }

  /// Atomically merges an off-actor summary result onto the latest manifest so any live recordings
  /// captured while the summary was running are never overwritten.
  func commitSummary(
    dayKey: String,
    config: DailyConfig,
    language: AppLanguage,
    markdown: String?,
    providerLabel: String?,
    summarizedSegmentIDs: [String],
    error: String?,
    report: @escaping @Sendable (ProgressUpdate) -> Void
  ) -> DailyManifest {
    let root = config.storageURL
    var manifest = DailyStorage.loadManifest(root: root, dayKey: dayKey)
    if let markdown {
      manifest.summaryMarkdown = markdown
      manifest.summaryProviderLabel = providerLabel
      manifest.summaryError = nil
      manifest.summaryUpdatedAt = Date()
      manifest.lastSummarizedSegmentIDs = summarizedSegmentIDs
    } else if let error {
      manifest.summaryError = error
    }
    do {
      try DailyStorage.saveManifest(manifest, root: root)
      _ = try DailyMarkdown.write(manifest, root: root, language: language)
      report(
        ProgressUpdate(
          phase: .idle, status: "", dayKey: dayKey, manifest: manifest,
          error: manifest.summaryError))
    } catch {
      report(
        ProgressUpdate(
          phase: .idle, status: "", dayKey: dayKey, manifest: manifest,
          error: error.localizedDescription))
    }
    return manifest
  }

  /// Convenience wrapper used by tests; executes transcription then summary cleanly.
  func summarizeDay(
    dayKey: String,
    forceRetranscribe: Bool,
    forceSummarize: Bool,
    config: DailyConfig,
    language: AppLanguage,
    report: @escaping @Sendable (ProgressUpdate) -> Void
  ) async -> DailyManifest {
    let manifest = await retranscribeDay(
      dayKey: dayKey, forceRetranscribe: forceRetranscribe,
      config: config, language: language, report: report)
    guard
      let snapshot = prepareSummarySnapshot(
        dayKey: dayKey, forceSummarize: forceSummarize, config: config)
    else {
      report(ProgressUpdate(phase: .idle, status: "", dayKey: dayKey, manifest: manifest, error: nil))
      return manifest
    }
    report(
      ProgressUpdate(
        phase: .summarizing,
        status: language.text(
          "正在使用 \(config.summaryProvider.title(language)) 生成每日总结…",
          "Summarizing day with \(config.summaryProvider.title(language))…"),
        dayKey: dayKey, manifest: nil, error: nil))
    do {
      let (markdown, providerLabel) = try await DailySummarizer.summarize(
        manifest: snapshot, config: config, language: language)
      let ids = snapshot.segments.filter { !$0.fullText.isEmpty }.map(\.id)
      return commitSummary(
        dayKey: dayKey, config: config, language: language,
        markdown: markdown, providerLabel: providerLabel,
        summarizedSegmentIDs: ids, error: nil, report: report)
    } catch {
      return commitSummary(
        dayKey: dayKey, config: config, language: language,
        markdown: nil, providerLabel: nil, summarizedSegmentIDs: [],
        error: error.localizedDescription, report: report)
    }
  }
}

/// Main-actor coordinator bridging transmitter state, live audio capture, internal USB drive mount
/// monitoring, and the serialized daily pipeline.
final class DailyJournal: ObservableObject {
  @Published private(set) var config: DailyConfig
  @Published private(set) var micAuthorized: Bool
  @Published private(set) var isCapturing = false
  @Published private(set) var isCapturingMic = false
  @Published private(set) var isCapturingSystemAudio = false
  @Published private(set) var systemAudioState: SystemAudioState = .inactive
  @Published private(set) var systemAudioLevel: Float = 0
  @Published private(set) var systemAudioVoiceActive = false
  @Published private(set) var systemAudioError: String?
  @Published private(set) var excludedMusicApps: [MusicAppExclusion.Rule] = []
  @Published private(set) var diarizerModelState: LocalDiarizerModelState
  @Published private(set) var isVoiceActive = false
  @Published private(set) var liveLevel: Float = 0
  @Published private(set) var isProcessing = false
  @Published private(set) var pipelinePhase: DailyPipelinePhase = .idle
  @Published private(set) var pendingJobCount = 0
  @Published private(set) var statusDetail = ""
  @Published private(set) var noticeMessage: String?
  @Published private(set) var lastError: String?
  @Published private(set) var todayManifest: DailyManifest

  private let preview: Bool
  private let defaults: UserDefaults?
  var languageProvider: () -> AppLanguage
  var onEnableChanged: () -> Void
  private let pipeline = DailyPipelineActor()
  private let capture = LiveMicCapture()
  private let systemCapture = SystemAudioCapture()
  private let speakerRefTap = SpeakerReferenceTap()
  private var isRunningSpeakerRefTap = false
  private var systemAudioPermissionConfirmed = false
  private var micLevel: Float = 0
  private var micVoiceActive = false
  private var transmitterConnected = false
  private var activeCaptureDayKey: String?
  private var sessionHadChunks = false
  private var retryCaptureWork: DispatchWorkItem?
  private var mountObserver: NSObjectProtocol?
  private var pendingJobs = 0
  private var phaseEnteredAt = Date.distantPast
  private var settlePhaseWork: DispatchWorkItem?
  private var clearNoticeWork: DispatchWorkItem?
  private static let minPhaseHoldSeconds: TimeInterval = 1.6
  private static let settleGraceSeconds: TimeInterval = 0.75
  private static let systemAudioPermissionConfirmedKey = "daily.systemAudioPermissionConfirmed"

  init(
    preview: Bool,
    defaults: UserDefaults?,
    language: @escaping () -> AppLanguage = { .chinese },
    onEnableChanged: @escaping () -> Void = {}
  ) {
    self.preview = preview
    self.defaults = defaults
    self.languageProvider = language
    self.onEnableChanged = onEnableChanged
    var loaded = defaults.map(DailyConfig.load(from:)) ?? DailyConfig()
    if preview {
      loaded.enabled = true
      loaded.captureSystemAudio = true
    }
    self.config = loaded
    self.systemAudioPermissionConfirmed =
      preview ? true : (defaults?.bool(forKey: Self.systemAudioPermissionConfirmedKey) ?? false)
    self.micAuthorized =
      preview ? true : AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    self.diarizerModelState =
      preview ? .ready : (LocalSpeakerDiarizer.isDownloaded() ? .ready : .notDownloaded)
    let today = DailyStorage.dayKey(for: Date())
    if preview {
      let now = Date()
      self.isCapturing = true
      self.isCapturingMic = true
      self.isCapturingSystemAudio = true
      self.systemAudioState = .receivingAudio
      self.systemAudioLevel = 0.42
      self.liveLevel = 0.72
      self.pipelinePhase = .transcribing
      self.statusDetail = "正在转录实时语音…"
      self.todayManifest = DailyManifest(
        dayKey: today,
        segments: [
          DailySegment(
            id: "preview-1", source: .live, sourceDetail: nil,
            startDate: now.addingTimeInterval(-19800), endDate: now.addingTimeInterval(-19400),
            rawDuration: 600, voicedDuration: 240, mergedOffset: 0, mergedDuration: 240,
            transcript: [
              TranscriptLine(
                startOffset: 0, endOffset: 5, wallClock: now.addingTimeInterval(-19800),
                text: "确认了单声道设置和发射器自动切麦方案，插在 CalDigit 扩展坞上信号和电平都很稳定。")
            ], transcriptError: nil),
          DailySegment(
            id: "preview-2", source: .internal, sourceDetail: "TX01_MIC002_123015_enh.wav",
            startDate: now.addingTimeInterval(-14400), endDate: now.addingTimeInterval(-14100),
            rawDuration: 900, voicedDuration: 260, mergedOffset: 240, mergedDuration: 260,
            transcript: [
              TranscriptLine(
                startOffset: 0, endOffset: 5, wallClock: now.addingTimeInterval(-14400),
                text: "外出散步产品想法备忘：把每日录音汇总成结构化 Markdown 日报，并自动去重与电脑端重叠的时段。")
            ], transcriptError: nil),
          DailySegment(
            id: "preview-3", source: .live, sourceDetail: nil,
            startDate: now.addingTimeInterval(-10800), endDate: now.addingTimeInterval(-10500),
            rawDuration: 720, voicedDuration: 210, mergedOffset: 500, mergedDuration: 210,
            transcript: [
              TranscriptLine(
                startOffset: 0, endOffset: 5, wallClock: now.addingTimeInterval(-10800),
                text: "整理豆包 Seed-ASR 2.0、Gemini 3.5 Transcribe 与 OpenAI gpt-transcribe 语音模型选项。")
            ], transcriptError: nil),
          DailySegment(
            id: "preview-4", source: .systemAudio, sourceDetail: nil,
            startDate: now.addingTimeInterval(-7200), endDate: now.addingTimeInterval(-6920),
            rawDuration: 660, voicedDuration: 185, mergedOffset: 710, mergedDuration: 185,
            transcript: [
              TranscriptLine(
                startOffset: 0, endOffset: 11, wallClock: now.addingTimeInterval(-7200),
                text: "这周版本重点是把电脑系统音频人声也接进来，开会戴耳机也能完整记下对方说的重点。", speaker: "speaker_0"),
              TranscriptLine(
                startOffset: 12, endOffset: 23, wallClock: now.addingTimeInterval(-7188),
                text: "同意，纯背景音乐和提示音自动过滤掉，时间线里用独立标签标出电脑音频就行。", speaker: "speaker_1"),
            ], transcriptError: nil),
          DailySegment(
            id: "preview-5", source: .live, sourceDetail: nil,
            startDate: now.addingTimeInterval(-3600), endDate: now.addingTimeInterval(-3360),
            rawDuration: 540, voicedDuration: 155, mergedOffset: 895, mergedDuration: 155,
            transcript: [
              TranscriptLine(
                startOffset: 0, endOffset: 5, wallClock: now.addingTimeInterval(-3600),
                text: "优化语音端点检测：扩大 120–5200Hz 人声带通并拉长前后留白，避免说话首尾几个字被裁掉。")
            ], transcriptError: nil),
          DailySegment(
            id: "preview-6", source: .systemAudio, sourceDetail: nil,
            startDate: now.addingTimeInterval(-1800), endDate: now.addingTimeInterval(-1540),
            rawDuration: 480, voicedDuration: 132, mergedOffset: 1050, mergedDuration: 132,
            transcript: [
              TranscriptLine(
                startOffset: 0, endOffset: 12, wallClock: now.addingTimeInterval(-1800),
                text: "背景音乐下的人声过滤测试已经通过了，音乐再响也不会误触。", speaker: "speaker_0"),
              TranscriptLine(
                startOffset: 13, endOffset: 24, wallClock: now.addingTimeInterval(-1787),
                text: "那接下来把豆包和 Gemini 的说话人识别接进来，方便开会时区分不同人。", speaker: "speaker_1"),
              TranscriptLine(
                startOffset: 25, endOffset: 38, wallClock: now.addingTimeInterval(-1775),
                text: "没问题，时间线展开后按角色配色展示，复制和总结都会带上说话人标签。", speaker: "speaker_2"),
            ], transcriptError: nil),
          DailySegment(
            id: "preview-7", source: .live, sourceDetail: nil,
            startDate: now.addingTimeInterval(-420), endDate: now.addingTimeInterval(-310),
            rawDuration: 360, voicedDuration: 96, mergedOffset: 1182, mergedDuration: 96,
            transcript: [
              TranscriptLine(
                startOffset: 0, endOffset: 14, wallClock: now.addingTimeInterval(-420),
                text: "这版时间线展开后会把连续同一人的话合并成一段，并给不同说话人配上独立颜色标签。", speaker: "speaker_0"),
              TranscriptLine(
                startOffset: 15, endOffset: 29, wallClock: now.addingTimeInterval(-405),
                text: "看起来非常清晰，总结的时候也能直接分清谁提的观点和谁负责跟进。", speaker: "speaker_1"),
            ], transcriptError: nil),
        ],
        skippedOverlaps: [
          SkippedInternalSpan(
            fileName: "TX01_MIC001_094200_enh.wav",
            startDate: now.addingTimeInterval(-19800), endDate: now.addingTimeInterval(-19400),
            reason: "overlapped_with_live")
        ],
        totalLiveRawSeconds: 2220,
        totalSystemRawSeconds: 1140,
        totalInternalRawSeconds: 900,
        summaryMarkdown: "### 核心要点\n- 完成 VibeMic 每日录音与系统音频人声采集。",
        summaryUpdatedAt: now.addingTimeInterval(-600))
    } else {
      self.todayManifest = DailyStorage.loadManifest(root: loaded.storageURL, dayKey: today)
      startMountObserver()
    }
  }

  deinit {
    if let observer = mountObserver {
      NSWorkspace.shared.notificationCenter.removeObserver(observer)
    }
  }

  var todayDayKey: String { DailyStorage.dayKey(for: Date()) }
  var todayMarkdownURL: URL { DailyStorage.markdownURL(root: config.storageURL, dayKey: todayDayKey) }
  var todayMergedAudioURL: URL {
    DailyStorage.mergedAudioURL(root: config.storageURL, dayKey: todayDayKey)
  }

  func refreshMicAuthorization() {
    guard !preview else { return }
    let authorized = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    if authorized != micAuthorized {
      micAuthorized = authorized
      syncCaptureState()
    }
  }

  func requestMicrophoneAccess() {
    guard !preview else { return }
    let status = AVCaptureDevice.authorizationStatus(for: .audio)
    switch status {
    case .authorized:
      micAuthorized = true
      syncCaptureState()
    case .notDetermined:
      NSApp.activate(ignoringOtherApps: true)
      AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
        DispatchQueue.main.async {
          self?.micAuthorized = granted
          self?.syncCaptureState()
        }
      }
    default:
      if let url = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
      {
        NSWorkspace.shared.open(url)
      }
    }
  }

  func setEnabled(_ enabled: Bool) {
    guard config.enabled != enabled else { return }
    let wasCapturing = isCapturing
    config.enabled = enabled
    saveConfig()
    if enabled && !preview {
      let status = AVCaptureDevice.authorizationStatus(for: .audio)
      if status == .notDetermined {
        requestMicrophoneAccess()
      } else {
        micAuthorized = status == .authorized
      }
    }
    onEnableChanged()
    syncCaptureState()
    if !enabled && wasCapturing && config.autoSummarize && sessionHadChunks {
      let dayKey = activeCaptureDayKey ?? todayDayKey
      sessionHadChunks = false
      scheduleSummarize(dayKey: dayKey, forceRetranscribe: false, forceSummarize: false)
    }
  }

  func setCaptureSystemAudio(_ enabled: Bool) {
    guard config.captureSystemAudio != enabled else { return }
    let wasCapturingSys = isCapturingSystemAudio
    config.captureSystemAudio = enabled
    systemAudioError = nil
    saveConfig()
    onEnableChanged()
    syncCaptureState()
    if !enabled && wasCapturingSys && config.autoSummarize && sessionHadChunks {
      let dayKey = activeCaptureDayKey ?? todayDayKey
      sessionHadChunks = false
      scheduleSummarize(dayKey: dayKey, forceRetranscribe: false, forceSummarize: false)
    }
  }

  func setExcludeMusicApps(_ enabled: Bool) {
    guard config.excludeMusicApps != enabled else { return }
    config.excludeMusicApps = enabled
    saveConfig()
    if !enabled {
      excludedMusicApps = []
    }
    if !preview && isCapturingSystemAudio {
      systemCapture.setExcludeMusicApps(enabled, feedsEchoReference: !enabled)
    }
    syncSpeakerReferenceTap()
  }

  func openSystemAudioPrivacySettings() {
    guard !preview else { return }
    // On macOS 15+/26, Apple groups "System Audio Recording Only" inside Screen & System Audio Recording.
    let urls = [
      "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_ScreenCapture",
      "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture",
    ]
    for raw in urls {
      if let url = URL(string: raw), NSWorkspace.shared.open(url) {
        return
      }
    }
  }

  func downloadDiarizerModels() {
    guard !preview else { return }
    if case .downloading = diarizerModelState { return }
    if LocalSpeakerDiarizer.isDownloaded() {
      diarizerModelState = .ready
      return
    }
    diarizerModelState = .downloading(0.01)
    Task { [weak self] in
      guard let self else { return }
      do {
        try await LocalSpeakerDiarizer.shared.downloadModels { [weak self] pct in
          DispatchQueue.main.async {
            self?.diarizerModelState = .downloading(pct)
          }
        }
        await MainActor.run {
          self.diarizerModelState = .ready
        }
      } catch {
        await MainActor.run {
          self.diarizerModelState = .failed(error.localizedDescription)
        }
      }
    }
  }

  func updateConfig(_ mutate: (inout DailyConfig) -> Void) {
    let wasEnabled = config.enabled
    let oldPath = config.storagePath
    mutate(&config)
    saveConfig()
    if config.storagePath != oldPath && !preview {
      reloadTodayManifest()
    }
    if config.enabled != wasEnabled {
      onEnableChanged()
    }
    syncCaptureState()
  }

  func setTransmitterConnected(_ connected: Bool) {
    guard transmitterConnected != connected else { return }
    let wasConnected = transmitterConnected
    transmitterConnected = connected
    syncCaptureState()
    if wasConnected && !connected && config.enabled && config.autoSummarize && sessionHadChunks {
      let dayKey = activeCaptureDayKey ?? todayDayKey
      sessionHadChunks = false
      scheduleSummarize(dayKey: dayKey, forceRetranscribe: false, forceSummarize: false)
    }
  }

  func reloadTodayManifest() {
    guard !preview else { return }
    todayManifest = DailyStorage.loadManifest(root: config.storageURL, dayKey: todayDayKey)
  }

  func dismissError() {
    lastError = nil
  }

  func scanMountedTransmitter(manual: Bool = false) {
    guard !preview else { return }
    let volumes = InternalRecordingImporter.mountedDJIVolumes()
    if volumes.isEmpty {
      if manual {
        let lang = languageProvider()
        showNotice(
          lang.text(
            "未检测到已挂载的 DJI 发射器存储盘（请用 USB-C 连接发射器或充电盒）",
            "No mounted DJI transmitter drive found (connect via USB-C)"))
      }
      return
    }
    for volume in volumes {
      importFromDirectory(volume)
    }
  }

  func importFromDirectory(_ url: URL) {
    guard !preview else { return }
    let cfg = config
    let lang = languageProvider()
    runPipelineJob(initialPhase: .importing) { [weak self] in
      guard let self else { return }
      let result = await self.pipeline.importInternalRecordings(
        from: url, config: cfg, language: lang
      ) { [weak self] update in
        DispatchQueue.main.async { self?.apply(update) }
      }
      await MainActor.run {
        if result.importedFiles > 0 {
          self.showNotice(
            lang.text(
              "已导入 \(result.importedFiles) 个发射器内录",
              "Imported \(result.importedFiles) internal recording(s)"))
        } else {
          self.showNotice(
            lang.text(
              "未发现新的发射器内录文件",
              "No new internal recordings found"))
        }
        self.reloadTodayManifest()
        if cfg.enableSpeakerDiarization {
          for dayKey in result.affectedDays {
            self.scheduleAsyncDiarization(dayKey: dayKey, segmentIDs: nil)
          }
        }
        if cfg.autoSummarize {
          for dayKey in result.affectedDays {
            self.scheduleSummarize(dayKey: dayKey, forceRetranscribe: false, forceSummarize: true)
          }
        }
      }
    }
  }

  func summarizeToday(forceRetranscribe: Bool = false) {
    guard !preview else { return }
    scheduleSummarize(
      dayKey: todayDayKey, forceRetranscribe: forceRetranscribe, forceSummarize: true)
  }

  func openTodayMarkdown() {
    guard !preview else { return }
    let root = config.storageURL
    let day = todayDayKey
    let mdURL = DailyStorage.markdownURL(root: root, dayKey: day)
    if !FileManager.default.fileExists(atPath: mdURL.path) {
      let manifest = DailyStorage.loadManifest(root: root, dayKey: day)
      _ = try? DailyMarkdown.write(manifest, root: root, language: languageProvider())
    }
    NSWorkspace.shared.open(mdURL)
  }

  func openStorageFolder() {
    guard !preview else { return }
    let root = config.storageURL
    try? DailyStorage.ensureDirectory(root)
    NSWorkspace.shared.open(root)
  }

  func shutdown(_ done: @escaping @MainActor () -> Void) {
    retryCaptureWork?.cancel()
    retryCaptureWork = nil
    DailySummarizer.cancelAllActiveCLIs()
    let stopMic = isCapturingMic
    let stopSys = isCapturingSystemAudio
    let stopRef = isRunningSpeakerRefTap
    guard stopMic || stopSys || stopRef else {
      done()
      return
    }
    isCapturingMic = false
    isCapturingSystemAudio = false
    isRunningSpeakerRefTap = false
    isCapturing = false
    isVoiceActive = false
    micVoiceActive = false
    systemAudioVoiceActive = false
    micLevel = 0
    systemAudioLevel = 0
    liveLevel = 0
    systemAudioState = .inactive

    let group = DispatchGroup()
    if stopMic {
      group.enter()
      capture.stop { group.leave() }
    }
    if stopSys {
      group.enter()
      systemCapture.stop { group.leave() }
    }
    if stopRef {
      group.enter()
      speakerRefTap.stop { group.leave() }
    }
    group.notify(queue: .main) {
      MainActor.assumeIsolated { done() }
    }
  }

  // MARK: - Internal Coordination

  private func saveConfig() {
    if let defaults { config.save(to: defaults) }
  }

  private func updateAggregatedMeters() {
    isCapturing = isCapturingMic || isCapturingSystemAudio
    isVoiceActive = micVoiceActive || systemAudioVoiceActive
    liveLevel = max(micLevel, systemAudioLevel)
  }

  private func startMountObserver() {
    mountObserver = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didMountNotification, object: nil, queue: .main
    ) { [weak self] note in
      MainActor.assumeIsolated {
        guard let self, self.config.autoImportInternal else { return }
        if let url = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL {
          DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            guard let self else { return }
            let volumes = InternalRecordingImporter.mountedDJIVolumes()
            if volumes.contains(url) {
              self.importFromDirectory(url)
            }
          }
        }
      }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
      guard let self, self.config.autoImportInternal else { return }
      self.scanMountedTransmitter(manual: false)
    }
  }

  private func syncCaptureState() {
    guard !preview else { return }
    retryCaptureWork?.cancel()
    retryCaptureWork = nil

    let shouldCaptureMic = config.enabled && transmitterConnected && micAuthorized
    if shouldCaptureMic && !isCapturingMic {
      startLiveCapture(attempt: 1)
    } else if !shouldCaptureMic && isCapturingMic {
      isCapturingMic = false
      micVoiceActive = false
      micLevel = 0
      updateAggregatedMeters()
      capture.stop()
    }

    let shouldCaptureSystem = config.enabled && config.captureSystemAudio
    if shouldCaptureSystem && !isCapturingSystemAudio {
      startSystemAudioCapture()
    } else if !shouldCaptureSystem && isCapturingSystemAudio {
      isCapturingSystemAudio = false
      systemAudioVoiceActive = false
      systemAudioLevel = 0
      systemAudioState = .inactive
      excludedMusicApps = []
      updateAggregatedMeters()
      systemCapture.stop()
    } else if !shouldCaptureSystem {
      systemAudioState = .inactive
      if !config.captureSystemAudio { systemAudioError = nil }
    }

    syncSpeakerReferenceTap()
  }

  /// Keeps a lightweight full-mix loudspeaker tap feeding `AcousticEchoCanceller` whenever live
  /// mic recording is active and `SystemAudioCapture` is not already providing the un-excluded mix
  /// (for example when `excludeMusicApps` filters QQ Music / Spotify out of `SystemAudioCapture`,
  /// or when system-audio recording is off but TCC permission was already granted previously).
  private func syncSpeakerReferenceTap() {
    guard !preview else { return }
    let systemAlreadyFeedsFullMix = isCapturingSystemAudio && !config.excludeMusicApps
    let hasPermissionToTap = config.captureSystemAudio || systemAudioPermissionConfirmed
    let shouldRunRef = isCapturingMic && !systemAlreadyFeedsFullMix && hasPermissionToTap

    if shouldRunRef && !isRunningSpeakerRefTap {
      isRunningSpeakerRefTap = true
      speakerRefTap.start()
    } else if !shouldRunRef && isRunningSpeakerRefTap {
      isRunningSpeakerRefTap = false
      speakerRefTap.stop()
    }
  }

  private func startLiveCapture(attempt: Int) {
    guard config.enabled && transmitterConnected && micAuthorized else { return }
    guard let deviceID = MicInput.receiverDeviceID() else {
      if attempt < 4 {
        let work = DispatchWorkItem { [weak self] in
          MainActor.assumeIsolated { self?.startLiveCapture(attempt: attempt + 1) }
        }
        retryCaptureWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: work)
      }
      return
    }

    let stagingDir = config.storageURL.appendingPathComponent(".live-staging", isDirectory: true)
    activeCaptureDayKey = todayDayKey
    isCapturingMic = true
    lastError = nil
    updateAggregatedMeters()
    syncSpeakerReferenceTap()

    capture.start(
      deviceID: deviceID,
      workDirectory: stagingDir,
      onChunkReady: { [weak self] chunk in
        DispatchQueue.main.async { self?.handleCompletedChunk(chunk, source: .live) }
      },
      onMeter: { [weak self] level, voice in
        DispatchQueue.main.async {
          guard let self else { return }
          self.micLevel = level
          self.micVoiceActive = voice
          self.updateAggregatedMeters()
        }
      },
      onRawElapsed: { [weak self] seconds, markDate in
        DispatchQueue.main.async { self?.handleRawElapsed(seconds, markDate: markDate, isSystem: false) }
      },
      onError: { [weak self] message in
        DispatchQueue.main.async {
          guard let self else { return }
          self.lastError = message
          self.isCapturingMic = false
          self.micLevel = 0
          self.micVoiceActive = false
          self.updateAggregatedMeters()
          self.syncSpeakerReferenceTap()
        }
      })
  }

  private func startSystemAudioCapture() {
    guard config.enabled && config.captureSystemAudio else { return }
    let stagingDir = config.storageURL.appendingPathComponent(".live-staging", isDirectory: true)
    activeCaptureDayKey = todayDayKey
    isCapturingSystemAudio = true
    systemAudioError = nil
    systemAudioState = .active
    updateAggregatedMeters()

    systemCapture.start(
      workDirectory: stagingDir,
      excludeMusicApps: config.excludeMusicApps,
      feedsEchoReference: !config.excludeMusicApps,
      onChunkReady: { [weak self] chunk in
        DispatchQueue.main.async { self?.handleCompletedChunk(chunk, source: .systemAudio) }
      },
      onMeter: { [weak self] level, voice in
        DispatchQueue.main.async {
          guard let self else { return }
          self.systemAudioLevel = level
          self.systemAudioVoiceActive = voice
          self.updateAggregatedMeters()
        }
      },
      onRawElapsed: { [weak self] seconds, markDate in
        DispatchQueue.main.async { self?.handleRawElapsed(seconds, markDate: markDate, isSystem: true) }
      },
      onSignalConfirmed: { [weak self] in
        DispatchQueue.main.async {
          guard let self, self.isCapturingSystemAudio else { return }
          self.systemAudioState = .receivingAudio
          self.systemAudioError = nil
          if !self.systemAudioPermissionConfirmed {
            self.systemAudioPermissionConfirmed = true
            self.defaults?.set(true, forKey: Self.systemAudioPermissionConfirmedKey)
            self.syncSpeakerReferenceTap()
          }
        }
      },
      onExcludedAppsChanged: { [weak self] apps in
        DispatchQueue.main.async {
          guard let self else { return }
          self.excludedMusicApps = apps
        }
      },
      onError: { [weak self] message in
        DispatchQueue.main.async {
          guard let self else { return }
          self.systemAudioError = message
          self.systemAudioState = .failed(message)
          self.isCapturingSystemAudio = false
          self.systemAudioLevel = 0
          self.systemAudioVoiceActive = false
          self.excludedMusicApps = []
          self.updateAggregatedMeters()
          self.syncSpeakerReferenceTap()
        }
      })
  }

  private func handleRawElapsed(_ seconds: Double, markDate: Date, isSystem: Bool) {
    let markDay = DailyStorage.dayKey(for: markDate)
    let nowDay = todayDayKey
    let root = config.storageURL
    let lang = languageProvider()
    Task {
      let manifest =
        isSystem
        ? await pipeline.recordRawSystemSeconds(
          seconds, dayKey: markDay, root: root, language: lang)
        : await pipeline.recordRawLiveSeconds(
          seconds, dayKey: markDay, root: root, language: lang)
      await MainActor.run {
        if markDay == self.todayDayKey {
          self.todayManifest = manifest
        }
        if markDay != nowDay && self.config.autoSummarize {
          self.activeCaptureDayKey = nowDay
          self.scheduleSummarize(dayKey: markDay, forceRetranscribe: false, forceSummarize: false)
        }
      }
    }
  }

  private func handleCompletedChunk(_ chunk: CompletedLiveChunk, source: RecordingSource) {
    sessionHadChunks = true
    activeCaptureDayKey = DailyStorage.dayKey(for: chunk.startDate)
    let cfg = config
    let lang = languageProvider()
    let priorIDs = Set(todayManifest.segments.map(\.id))
    runPipelineJob(initialPhase: .transcribing) { [weak self] in
      guard let self else { return }
      let manifest = await self.pipeline.ingestLiveChunk(
        chunk, source: source, config: cfg, language: lang
      ) { [weak self] update in
        DispatchQueue.main.async { self?.apply(update) }
      }
      await MainActor.run {
        if manifest.dayKey == self.todayDayKey {
          self.todayManifest = manifest
        }
      }
      if cfg.enableSpeakerDiarization {
        let newIDs = manifest.segments
          .filter { !priorIDs.contains($0.id) && !$0.hasSpeakers && !$0.fullText.isEmpty }
          .map(\.id)
        if !newIDs.isEmpty {
          await MainActor.run {
            self.scheduleAsyncDiarization(dayKey: manifest.dayKey, segmentIDs: newIDs)
          }
        }
      }
    }
  }

  /// Runs on-device CoreML Pyannote + WeSpeaker speaker diarization asynchronously off-actor
  /// so live Doubao / Apple transcription is never delayed while speaker labels backfill smoothly.
  private func scheduleAsyncDiarization(dayKey: String, segmentIDs: [String]?) {
    let cfg = config
    let lang = languageProvider()
    guard cfg.enableSpeakerDiarization else { return }
    runPipelineJob(initialPhase: .diarizing) { [weak self] in
      guard let self else { return }
      await self.runLocalDiarizationPass(
        dayKey: dayKey, segmentIDs: segmentIDs, config: cfg, language: lang)
    }
  }

  private func runLocalDiarizationPass(
    dayKey: String,
    segmentIDs: [String]?,
    config cfg: DailyConfig,
    language lang: AppLanguage
  ) async {
    let root = cfg.storageURL
    let current = DailyStorage.loadManifest(root: root, dayKey: dayKey)
    let targets: [String] = {
      if let segmentIDs { return segmentIDs }
      return current.segments
        .filter { !$0.hasSpeakers && !$0.fullText.isEmpty }
        .map(\.id)
    }()
    guard !targets.isEmpty else { return }

    let report: @Sendable (DailyPipelineActor.ProgressUpdate) -> Void = { [weak self] update in
      DispatchQueue.main.async { self?.apply(update) }
    }

    for (pos, segID) in targets.enumerated() {
      guard
        let extracted = await pipeline.extractSegmentForDiarization(
          dayKey: dayKey, segmentID: segID, root: root)
      else { continue }
      defer { try? FileManager.default.removeItem(at: extracted.sliceURL) }

      let statusText =
        targets.count > 1
        ? lang.text(
          "正在本机识别说话人 (\(pos + 1)/\(targets.count))…",
          "Identifying speakers locally (\(pos + 1)/\(targets.count))…")
        : lang.text("正在本机识别说话人…", "Identifying speakers locally…")
      report(
        DailyPipelineActor.ProgressUpdate(
          phase: .diarizing, status: statusText, dayKey: dayKey, manifest: nil, error: nil))

      do {
        let attributed = try await LocalSpeakerDiarizer.shared.attributeSpeakers(
          to: extracted.lines, audioURL: extracted.sliceURL
        ) { [weak self] pct in
          DispatchQueue.main.async {
            guard let self else { return }
            self.diarizerModelState = pct >= 1.0 ? .ready : .downloading(pct)
            if pct < 1.0 {
              self.setActivePhase(
                .diarizing,
                detail: lang.text(
                  "首次下载本地声纹模型 (\(Int((pct * 100).rounded()))%)…",
                  "Downloading local voiceprint model (\(Int((pct * 100).rounded()))%)…"))
            }
          }
        }
        await MainActor.run { self.diarizerModelState = .ready }
        let updated = await pipeline.commitDiarizedLines(
          dayKey: dayKey, segmentID: segID, lines: attributed,
          root: root, language: lang, report: report)
        await MainActor.run {
          if updated.dayKey == self.todayDayKey {
            self.todayManifest = updated
          }
        }
      } catch {
        await MainActor.run {
          if !LocalSpeakerDiarizer.isDownloaded() {
            self.diarizerModelState = .failed(error.localizedDescription)
          }
        }
        report(
          DailyPipelineActor.ProgressUpdate(
            phase: .idle, status: "", dayKey: dayKey, manifest: nil,
            error: error.localizedDescription))
        break
      }
    }
  }

  private func scheduleSummarize(dayKey: String, forceRetranscribe: Bool, forceSummarize: Bool) {
    let cfg = config
    let lang = languageProvider()
    let phase: DailyPipelinePhase = forceRetranscribe ? .transcribing : .summarizing
    runPipelineJob(initialPhase: phase) { [weak self] in
      guard let self else { return }
      let report: @Sendable (DailyPipelineActor.ProgressUpdate) -> Void = { [weak self] update in
        DispatchQueue.main.async { self?.apply(update) }
      }
      // Step 1 (actor-serialized): extract & transcribe only needed segments.
      let afterTx = await self.pipeline.retranscribeDay(
        dayKey: dayKey, forceRetranscribe: forceRetranscribe,
        config: cfg, language: lang, report: report)
      await MainActor.run {
        if afterTx.dayKey == self.todayDayKey {
          self.todayManifest = afterTx
        }
      }

      // Step 1.5 (off-actor CoreML ANE): backfill speaker labels on segments lacking cloud speakers.
      if cfg.enableSpeakerDiarization {
        let missingSpeakers = afterTx.segments
          .filter { !$0.hasSpeakers && !$0.fullText.isEmpty }
          .map(\.id)
        if !missingSpeakers.isEmpty {
          await self.runLocalDiarizationPass(
            dayKey: dayKey, segmentIDs: missingSpeakers, config: cfg, language: lang)
        }
      }

      // Step 2 (off-actor!): run the slow LLM/CLI summary without blocking live Doubao/cloud transcription!
      guard
        let snapshot = await self.pipeline.prepareSummarySnapshot(
          dayKey: dayKey, forceSummarize: forceSummarize, config: cfg)
      else {
        report(
          DailyPipelineActor.ProgressUpdate(
            phase: .idle, status: "", dayKey: dayKey, manifest: afterTx, error: nil))
        return
      }

      report(
        DailyPipelineActor.ProgressUpdate(
          phase: .summarizing,
          status: lang.text(
            "正在使用 \(cfg.summaryProvider.title(lang)) 生成每日总结…",
            "Summarizing day with \(cfg.summaryProvider.title(lang))…"),
          dayKey: dayKey, manifest: nil, error: nil))

      let resultMarkdown: String?
      let resultLabel: String?
      let resultErr: String?
      do {
        let (md, label) = try await DailySummarizer.summarize(
          manifest: snapshot, config: cfg, language: lang)
        resultMarkdown = md
        resultLabel = label
        resultErr = nil
      } catch {
        resultMarkdown = nil
        resultLabel = nil
        resultErr = error.localizedDescription
      }

      // Step 3 (actor-serialized 1ms commit): merge summary onto latest manifest preserving live recordings.
      let summarizedIDs = snapshot.segments.filter { !$0.fullText.isEmpty }.map(\.id)
      let finalManifest = await self.pipeline.commitSummary(
        dayKey: dayKey, config: cfg, language: lang,
        markdown: resultMarkdown, providerLabel: resultLabel,
        summarizedSegmentIDs: summarizedIDs, error: resultErr, report: report)
      await MainActor.run {
        if finalManifest.dayKey == self.todayDayKey {
          self.todayManifest = finalManifest
        }
      }
    }
  }

  private func showNotice(_ text: String) {
    clearNoticeWork?.cancel()
    noticeMessage = text
    let work = DispatchWorkItem { [weak self] in
      MainActor.assumeIsolated { self?.noticeMessage = nil }
    }
    clearNoticeWork = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 5.0, execute: work)
  }

  private func setActivePhase(_ phase: DailyPipelinePhase, detail: String? = nil) {
    settlePhaseWork?.cancel()
    settlePhaseWork = nil
    if pipelinePhase != phase {
      pipelinePhase = phase
      phaseEnteredAt = Date()
    }
    if let detail, !detail.isEmpty {
      statusDetail = detail
    }
  }

  private func schedulePhaseIdleIfDone() {
    guard pendingJobs == 0, pipelinePhase != .idle else { return }
    settlePhaseWork?.cancel()
    let elapsed = Date().timeIntervalSince(phaseEnteredAt)
    let delay = max(Self.settleGraceSeconds, Self.minPhaseHoldSeconds - elapsed)
    let work = DispatchWorkItem { [weak self] in
      MainActor.assumeIsolated {
        guard let self, self.pendingJobs == 0 else { return }
        self.pipelinePhase = .idle
        self.statusDetail = ""
      }
    }
    settlePhaseWork = work
    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
  }

  private func runPipelineJob(
    initialPhase: DailyPipelinePhase,
    _ work: @escaping () async -> Void
  ) {
    pendingJobs += 1
    pendingJobCount = pendingJobs
    isProcessing = true
    setActivePhase(initialPhase)
    Task {
      await work()
      await MainActor.run {
        self.pendingJobs = max(0, self.pendingJobs - 1)
        self.pendingJobCount = self.pendingJobs
        if self.pendingJobs == 0 {
          self.isProcessing = false
          self.schedulePhaseIdleIfDone()
        }
      }
    }
  }

  private func apply(_ update: DailyPipelineActor.ProgressUpdate) {
    if update.phase != .idle {
      setActivePhase(update.phase, detail: update.status)
    } else if pendingJobs <= 1 {
      schedulePhaseIdleIfDone()
    }
    if let err = update.error {
      lastError = err
    } else if update.manifest != nil {
      lastError = nil
    }
    if let manifest = update.manifest, manifest.dayKey == todayDayKey {
      todayManifest = manifest
    }
  }
}
