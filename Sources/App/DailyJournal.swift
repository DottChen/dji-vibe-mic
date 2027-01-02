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

  /// Runs ASR transcription and local CoreML speaker diarization + voiceprint matching CONCURRENTLY
  /// (`async let`) whenever local models are ready, so speaker names and compact 256-dim voiceprints
  /// land on the very first write with zero added latency and zero post-transcription re-export.
  private func transcribeAndMatchSpeakers(
    clipURL: URL,
    segmentStart: Date,
    config: DailyConfig,
    onProgress: @escaping @Sendable (String) -> Void
  ) async -> (lines: [TranscriptLine]?, embeddings: [String: CachedSpeakerEmbedding], error: String?) {
    let runLocalParallel = config.enableSpeakerDiarization && LocalSpeakerDiarizer.isDownloaded()
    async let localDiarTask: DiarizationOutput? =
      runLocalParallel
      ? (try? await LocalSpeakerDiarizer.shared.diarizeDetailed(audioURL: clipURL))
      : nil

    var lines: [TranscriptLine]?
    var txErr: String?
    do {
      lines = try await SpeechTranscriptionService.transcribe(
        audioURL: clipURL, segmentStart: segmentStart, config: config, onStatus: onProgress)
    } catch {
      txErr = error.localizedDescription
    }

    let localDiar = await localDiarTask
    guard var currentLines = lines, !currentLines.isEmpty, runLocalParallel else {
      return (lines, [:], txErr)
    }

    let profiles = VoiceprintStore.shared.allProfiles()
    let hasCloudSpeakers = currentLines.contains { SpeakerIdentity.normalize($0.speaker) != nil }
    var embeddings: [String: CachedSpeakerEmbedding] = [:]

    if !hasCloudSpeakers, let diar = localDiar, !diar.spans.isEmpty {
      let matched = LocalSpeakerDiarizer.applyPrecomputedDiarization(
        diar, to: currentLines, profiles: profiles)
      currentLines = matched.lines
      embeddings = matched.speakerEmbeddings
    } else if hasCloudSpeakers {
      if let matched = try? await LocalSpeakerDiarizer.shared.identifyNamedSpeakers(
        in: currentLines, audioURL: clipURL, profiles: profiles,
        cacheEmbeddingsEvenIfNoProfiles: true)
      {
        currentLines = matched.lines
        embeddings = matched.speakerEmbeddings
      }
    } else if let vp = try? await LocalSpeakerDiarizer.shared.extractSingleSpeakerVoiceprint(
      audioURL: clipURL, minActiveSamples: LocalSpeakerDiarizer.minActiveSamplesForMatching)
    {
      // Short single-speaker clip where Pyannote emitted no span: still match & cache clean v2 vector.
      let cached = CachedSpeakerEmbedding(embedding: vp.embedding, activeSeconds: vp.activeSeconds)
      let matched = VoiceprintStore.matchClusterEmbeddings(
        ["spk_1": vp.embedding], profiles: profiles,
        activeSecondsBySpeaker: ["spk_1": vp.activeSeconds])
      if let profile = matched["spk_1"] {
        currentLines = currentLines.map { line in
          TranscriptLine(
            startOffset: line.startOffset, endOffset: line.endOffset,
            wallClock: line.wallClock, text: line.text, speaker: profile.name)
        }
        embeddings[profile.name] = cached
      } else {
        embeddings["spk_1"] = cached
      }
    }

    return (currentLines, embeddings, txErr)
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
      var freshEmbeddings: [String: [String: CachedSpeakerEmbedding]] = [:]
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
        let tx = await transcribeAndMatchSpeakers(
          clipURL: clip.clipURL, segmentStart: clip.startDate, config: config
        ) { msg in
          report(
            ProgressUpdate(
              phase: .transcribing, status: msg, dayKey: dayKey, manifest: nil, error: nil))
        }
        var lines = tx.lines
        let txErr = tx.error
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

        let segID = UUID().uuidString
        let segment = DailySegment(
          id: segID,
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
        if !tx.embeddings.isEmpty {
          freshEmbeddings[segID] = tx.embeddings
        }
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

      if !freshEmbeddings.isEmpty {
        var cache = DayEmbeddingCache.load(root: root, dayKey: dayKey)
        for (segID, spkMap) in freshEmbeddings {
          var existing = cache[segID] ?? [:]
          for (k, v) in spkMap { existing[k] = v }
          cache[segID] = existing
        }
        DayEmbeddingCache.save(cache, root: root, dayKey: dayKey)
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
        var freshEmbeddings: [String: [String: CachedSpeakerEmbedding]] = [:]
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
          let tx = await transcribeAndMatchSpeakers(
            clipURL: clip.clipURL, segmentStart: clip.startDate, config: config
          ) { msg in
            report(
              ProgressUpdate(
                phase: .transcribing, status: msg, dayKey: dayKey, manifest: nil, error: nil))
          }
          let segID = UUID().uuidString
          let segment = DailySegment(
            id: segID,
            source: .internal,
            sourceDetail: file.fileName,
            startDate: clip.startDate,
            endDate: clip.endDate,
            rawDuration: clip.rawDuration,
            voicedDuration: clip.voicedDuration,
            mergedOffset: 0,
            mergedDuration: clip.voicedDuration,
            transcript: tx.lines,
            transcriptError: tx.error)
          pending.append(.init(segment: segment, clipURL: clip.clipURL))
          if !tx.embeddings.isEmpty {
            freshEmbeddings[segID] = tx.embeddings
          }
        }

        if !pending.isEmpty {
          let mergedURL = DailyStorage.mergedAudioURL(root: root, dayKey: dayKey)
          manifest.segments = try await DailyAudioMerger.merge(
            existingMergedURL: mergedURL, existingSegments: manifest.segments, newClips: pending)
          for item in pending { try? FileManager.default.removeItem(at: item.clipURL) }
          affectedDays.insert(dayKey)
        }

        if !freshEmbeddings.isEmpty {
          var cache = DayEmbeddingCache.load(root: root, dayKey: dayKey)
          for (segID, spkMap) in freshEmbeddings {
            var existing = cache[segID] ?? [:]
            for (k, v) in spkMap { existing[k] = v }
            cache[segID] = existing
          }
          DayEmbeddingCache.save(cache, root: root, dayKey: dayKey)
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

  /// Extracts a segment's slice from the day's merged M4A so on-device CoreML diarization and/or
  /// voiceprint recognition can run completely off-actor without blocking live transcription.
  func extractSegmentForDiarization(
    dayKey: String,
    segmentID: String,
    allowVoiceprintNamingOnly: Bool,
    root: URL
  ) async -> (sliceURL: URL, lines: [TranscriptLine], needsFullDiarization: Bool)? {
    let manifest = DailyStorage.loadManifest(root: root, dayKey: dayKey)
    guard let seg = manifest.segments.first(where: { $0.id == segmentID }),
      let lines = seg.transcript, !lines.isEmpty
    else { return nil }
    let needsFull = !seg.hasSpeakers
    let needsNamingOnly = !needsFull && allowVoiceprintNamingOnly && seg.hasGenericSpeakers
    guard needsFull || needsNamingOnly else { return nil }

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
      return (sliceURL, lines, needsFull)
    } catch {
      try? FileManager.default.removeItem(at: sliceURL)
      return nil
    }
  }

  /// Extracts a specific segment's slice from `<dayKey>-merged.m4a` to compute a speaker's voiceprint
  /// on demand (used when renaming an older or cloud-diarized segment lacking cached embeddings).
  func extractSegmentSlice(
    dayKey: String,
    segmentID: String,
    root: URL
  ) async -> (sliceURL: URL, segment: DailySegment)? {
    let manifest = DailyStorage.loadManifest(root: root, dayKey: dayKey)
    guard let seg = manifest.segments.first(where: { $0.id == segmentID }) else { return nil }
    let mergedURL = DailyStorage.mergedAudioURL(root: root, dayKey: dayKey)
    guard FileManager.default.fileExists(atPath: mergedURL.path), seg.mergedDuration >= 0.25 else {
      return nil
    }
    let workDir = DailyStorage.workDirectory(root: root, dayKey: dayKey)
    try? DailyStorage.ensureDirectory(workDir)
    let sliceURL = workDir.appendingPathComponent("vp-\(seg.id)-\(UUID().uuidString).m4a")
    do {
      try await DailyAudioMerger.extractSegment(
        from: mergedURL, offset: seg.mergedOffset, duration: seg.mergedDuration, to: sliceURL)
      return (sliceURL, seg)
    } catch {
      try? FileManager.default.removeItem(at: sliceURL)
      return nil
    }
  }

  /// Atomically commits asynchronously computed speaker tags & embeddings onto the latest manifest.
  func commitDiarizedLines(
    dayKey: String,
    segmentID: String,
    lines: [TranscriptLine],
    speakerEmbeddings: [String: CachedSpeakerEmbedding],
    root: URL,
    language: AppLanguage,
    report: @escaping @Sendable (ProgressUpdate) -> Void
  ) -> DailyManifest {
    var manifest = DailyStorage.loadManifest(root: root, dayKey: dayKey)
    if let idx = manifest.segments.firstIndex(where: { $0.id == segmentID }) {
      manifest.segments[idx].transcript = lines
      manifest.segments[idx].speakerEmbeddings = nil
      if !speakerEmbeddings.isEmpty {
        var cache = DayEmbeddingCache.load(root: root, dayKey: dayKey)
        var merged = cache[segmentID] ?? [:]
        for (k, v) in speakerEmbeddings { merged[k] = v }
        cache[segmentID] = merged
        DayEmbeddingCache.save(cache, root: root, dayKey: dayKey)
      }
      try? DailyStorage.saveManifest(manifest, root: root)
      _ = try? DailyMarkdown.write(manifest, root: root, language: language)
    }
    report(ProgressUpdate(phase: .idle, status: "", dayKey: dayKey, manifest: manifest, error: nil))
    return manifest
  }

  /// Renames a speaker inside a segment, locks it in `manualSpeakers` so auto-recalibration never
  /// overrides the user's explicit label, and updates its compact v2 embedding cache atomically.
  func renameSpeakerInSegment(
    dayKey: String,
    segmentID: String,
    oldSpeaker: String,
    newName: String,
    embedding: CachedSpeakerEmbedding?,
    lockAsManual: Bool = true,
    root: URL,
    language: AppLanguage
  ) -> (manifest: DailyManifest, cachedEmbedding: CachedSpeakerEmbedding?) {
    var manifest = DailyStorage.loadManifest(root: root, dayKey: dayKey)
    var cache = DayEmbeddingCache.load(root: root, dayKey: dayKey)
    var foundEmbedding: CachedSpeakerEmbedding? = embedding
    if let idx = manifest.segments.firstIndex(where: { $0.id == segmentID }) {
      if let lines = manifest.segments[idx].transcript {
        manifest.segments[idx].transcript = lines.map { line in
          if SpeakerIdentity.normalize(line.speaker) == SpeakerIdentity.normalize(oldSpeaker) {
            return TranscriptLine(
              startOffset: line.startOffset, endOffset: line.endOffset,
              wallClock: line.wallClock, text: line.text, speaker: newName)
          }
          return line
        }
      }
      if lockAsManual {
        var locked = manifest.segments[idx].manualSpeakers ?? []
        locked.removeAll { $0.caseInsensitiveCompare(oldSpeaker) == .orderedSame }
        if !locked.contains(where: { $0.caseInsensitiveCompare(newName) == .orderedSame }) {
          locked.append(newName)
        }
        manifest.segments[idx].manualSpeakers = locked
      }
      var embMap = cache[segmentID] ?? [:]
      if foundEmbedding == nil {
        foundEmbedding = embMap[oldSpeaker]
      }
      if let emb = foundEmbedding {
        embMap.removeValue(forKey: oldSpeaker)
        embMap[newName] = emb
        cache[segmentID] = embMap
        DayEmbeddingCache.save(cache, root: root, dayKey: dayKey)
      }
      manifest.segments[idx].speakerEmbeddings = nil
      try? DailyStorage.saveManifest(manifest, root: root)
      _ = try? DailyMarkdown.write(manifest, root: root, language: language)
    }
    return (manifest, foundEmbedding)
  }

  /// Reverts a wrongly assigned speaker label inside a segment back to an unnamed generic key
  /// (`spk_1`, `spk_2`, ...) and returns its cached v2 embedding for negative-feedback calibration.
  func rejectSpeakerInSegment(
    dayKey: String,
    segmentID: String,
    oldSpeaker: String,
    root: URL,
    language: AppLanguage
  ) -> (manifest: DailyManifest, cachedEmbedding: CachedSpeakerEmbedding?, genericKey: String?) {
    var manifest = DailyStorage.loadManifest(root: root, dayKey: dayKey)
    var cache = DayEmbeddingCache.load(root: root, dayKey: dayKey)
    guard let idx = manifest.segments.firstIndex(where: { $0.id == segmentID }) else {
      return (manifest, nil, nil)
    }
    let genericKey = manifest.segments[idx].nextAvailableGenericSpeakerKey(excluding: oldSpeaker)
    if let lines = manifest.segments[idx].transcript {
      manifest.segments[idx].transcript = lines.map { line in
        if SpeakerIdentity.normalize(line.speaker) == SpeakerIdentity.normalize(oldSpeaker) {
          return TranscriptLine(
            startOffset: line.startOffset, endOffset: line.endOffset,
            wallClock: line.wallClock, text: line.text, speaker: genericKey)
        }
        return line
      }
    }
    if var locked = manifest.segments[idx].manualSpeakers {
      locked.removeAll { $0.caseInsensitiveCompare(oldSpeaker) == .orderedSame }
      manifest.segments[idx].manualSpeakers = locked.isEmpty ? nil : locked
    }
    var embMap = cache[segmentID] ?? [:]
    let cached = embMap.removeValue(forKey: oldSpeaker)
    if let cached {
      embMap[genericKey] = cached
      cache[segmentID] = embMap
      DayEmbeddingCache.save(cache, root: root, dayKey: dayKey)
    }
    manifest.segments[idx].speakerEmbeddings = nil
    try? DailyStorage.saveManifest(manifest, root: root)
    _ = try? DailyMarkdown.write(manifest, root: root, language: language)
    return (manifest, cached, genericKey)
  }

  /// Merges freshly extracted v2 embeddings into compact `<dayKey>/.voiceprints.json`, matches
  /// generic speakers — and when `reevaluateAutoLabeled` is true, also re-calibrates non-manually-
  /// locked auto-labeled speakers (switching mislabeled names or reverting rejected voices to generic).
  func applyVoiceprintsAndEmbeddings(
    dayKey: String,
    extractedEmbeddings: [String: [String: CachedSpeakerEmbedding]] = [:],
    profiles: [VoiceprintProfile],
    reevaluateAutoLabeled: Bool = false,
    root: URL,
    language: AppLanguage
  ) -> (manifest: DailyManifest, matchedSegmentCount: Int) {
    var manifest = DailyStorage.loadManifest(root: root, dayKey: dayKey)
    var cache = DayEmbeddingCache.load(root: root, dayKey: dayKey)
    var cacheChanged = false
    var manifestChanged = false
    var transcriptsChanged = false
    var updatedSegments = 0

    for idx in manifest.segments.indices {
      let segID = manifest.segments[idx].id
      if manifest.segments[idx].speakerEmbeddings != nil {
        // Strip legacy v0.3.7/v0.3.8 inline zero-padded float arrays out of .daily-state.json.
        manifest.segments[idx].speakerEmbeddings = nil
        manifestChanged = true
      }
      if let fresh = extractedEmbeddings[segID], !fresh.isEmpty {
        var embMap = cache[segID] ?? [:]
        for (k, v) in fresh {
          embMap[k] = v
          cacheChanged = true
        }
        cache[segID] = embMap
      }

      guard let embMap = cache[segID], !embMap.isEmpty,
        let lines = manifest.segments[idx].transcript, !lines.isEmpty
      else { continue }

      let seg = manifest.segments[idx]
      let hadSpeakers = seg.hasSpeakers
      var candidateVecs: [String: [Float]] = [:]
      var candidateDurs: [String: Double] = [:]
      for (spkKey, item) in embMap {
        let isGeneric = SpeakerIdentity.customName(for: spkKey) == nil
        let canEvaluate =
          isGeneric || (reevaluateAutoLabeled && !seg.isSpeakerManuallyConfirmed(spkKey))
        if canEvaluate {
          candidateVecs[spkKey] = item.embedding
          candidateDurs[spkKey] = item.activeSeconds
        }
      }
      guard !candidateVecs.isEmpty else { continue }

      // Prevent assigning a profile already locked by another speaker in the same clip.
      let lockedNames = seg.manualSpeakerSet
      let availableProfiles = profiles.filter { !lockedNames.contains($0.name.lowercased()) }
      let matched = VoiceprintStore.matchClusterEmbeddings(
        candidateVecs, profiles: availableProfiles, activeSecondsBySpeaker: candidateDurs)

      var replacementMap: [String: String] = [:]
      var usedKeys = Set(seg.orderedSpeakers.map { $0.lowercased() })
      for oldKey in candidateVecs.keys.sorted() {
        let isGeneric = SpeakerIdentity.customName(for: oldKey) == nil
        if let profile = matched[oldKey] {
          if oldKey.caseInsensitiveCompare(profile.name) != .orderedSame {
            replacementMap[oldKey] = profile.name
          }
        } else if !isGeneric && reevaluateAutoLabeled {
          // Previously auto-labeled speaker no longer passes calibrated threshold / hard negatives:
          // cleanly revert to an unnamed generic key instead of keeping a wrong name.
          usedKeys.remove(oldKey.lowercased())
          var n = 1
          while usedKeys.contains("spk_\(n)") { n += 1 }
          let genericKey = "spk_\(n)"
          usedKeys.insert(genericKey)
          replacementMap[oldKey] = genericKey
        }
      }
      guard !replacementMap.isEmpty else { continue }

      var segTranscriptChanged = false
      if hadSpeakers {
        let updatedLines = lines.map { line -> TranscriptLine in
          if let spk = SpeakerIdentity.normalize(line.speaker), let nextKey = replacementMap[spk] {
            segTranscriptChanged = true
            return TranscriptLine(
              startOffset: line.startOffset, endOffset: line.endOffset,
              wallClock: line.wallClock, text: line.text, speaker: nextKey)
          }
          return line
        }
        if segTranscriptChanged {
          manifest.segments[idx].transcript = updatedLines
        }
      } else if let wholeClipName = replacementMap["spk_1"],
        SpeakerIdentity.customName(for: wholeClipName) != nil
      {
        segTranscriptChanged = true
        manifest.segments[idx].transcript = lines.map { line in
          TranscriptLine(
            startOffset: line.startOffset, endOffset: line.endOffset,
            wallClock: line.wallClock, text: line.text, speaker: wholeClipName)
        }
      }

      if segTranscriptChanged {
        transcriptsChanged = true
        manifestChanged = true
        cacheChanged = true
        updatedSegments += 1
        var nextEmbMap = embMap
        for (oldKey, nextKey) in replacementMap {
          if let cached = nextEmbMap.removeValue(forKey: oldKey) {
            nextEmbMap[nextKey] = cached
          }
        }
        cache[segID] = nextEmbMap
      }
    }

    if cacheChanged {
      DayEmbeddingCache.save(cache, root: root, dayKey: dayKey)
    }
    if manifestChanged {
      try? DailyStorage.saveManifest(manifest, root: root)
    }
    if transcriptsChanged {
      _ = try? DailyMarkdown.write(manifest, root: root, language: language)
    }
    return (manifest, updatedSegments)
  }

  /// Renames all occurrences of `oldName` to `newName` in `dayKey` (and its compact v2 embedding cache).
  func renameSpeakerAcrossDay(
    dayKey: String,
    oldName: String,
    newName: String,
    root: URL,
    language: AppLanguage
  ) -> DailyManifest {
    var manifest = DailyStorage.loadManifest(root: root, dayKey: dayKey)
    var cache = DayEmbeddingCache.load(root: root, dayKey: dayKey)
    var changed = false
    var cacheChanged = false
    for idx in manifest.segments.indices {
      let segID = manifest.segments[idx].id
      guard let lines = manifest.segments[idx].transcript else { continue }
      var segChanged = false
      let updated = lines.map { line -> TranscriptLine in
        if let spk = line.speaker, spk.caseInsensitiveCompare(oldName) == .orderedSame {
          segChanged = true
          return TranscriptLine(
            startOffset: line.startOffset, endOffset: line.endOffset,
            wallClock: line.wallClock, text: line.text, speaker: newName)
        }
        return line
      }
      if segChanged {
        changed = true
        manifest.segments[idx].transcript = updated
        if var locked = manifest.segments[idx].manualSpeakers {
          var renamedLocked = false
          for i in locked.indices where locked[i].caseInsensitiveCompare(oldName) == .orderedSame {
            locked[i] = newName
            renamedLocked = true
          }
          if renamedLocked { manifest.segments[idx].manualSpeakers = locked }
        }
        if var embMap = cache[segID], let vec = embMap.removeValue(forKey: oldName) {
          embMap[newName] = vec
          cache[segID] = embMap
          cacheChanged = true
        }
        manifest.segments[idx].speakerEmbeddings = nil
      }
    }
    if cacheChanged {
      DayEmbeddingCache.save(cache, root: root, dayKey: dayKey)
    }
    if changed {
      try? DailyStorage.saveManifest(manifest, root: root)
      _ = try? DailyMarkdown.write(manifest, root: root, language: language)
    }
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
  @Published private(set) var selectedDayKey: String
  @Published private(set) var selectedManifest: DailyManifest
  @Published private(set) var availableDayKeys: [String]
  @Published private(set) var voiceprintProfiles: [VoiceprintProfile]
  @Published private(set) var isRecordingVoiceprint = false
  @Published private(set) var isProcessingVoiceprint = false
  @Published private(set) var voiceprintRecordProgress: Double = 0
  @Published private(set) var voiceprintRecordLevel: Float = 0
  @Published private(set) var voiceprintError: String?

  private let preview: Bool
  private let defaults: UserDefaults?
  var languageProvider: () -> AppLanguage
  var onEnableChanged: () -> Void
  private let pipeline = DailyPipelineActor()
  private let capture = LiveMicCapture()
  private let systemCapture = SystemAudioCapture()
  private let speakerRefTap = SpeakerReferenceTap()
  private let voiceprintRecorder = VoiceprintSampleRecorder()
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
    self.selectedDayKey = today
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
      self.voiceprintProfiles = [
        VoiceprintProfile(
          id: "preview-vp-1", name: "Dott", embedding: [Float](repeating: 0.0625, count: 256),
          sampleCount: 6, colorIndex: 0, updatedAt: now.addingTimeInterval(-3600),
          correctionCount: 3),
        VoiceprintProfile(
          id: "preview-vp-2", name: "Alex", embedding: [Float](repeating: -0.0625, count: 256),
          sampleCount: 4, colorIndex: 1, updatedAt: now.addingTimeInterval(-1800),
          correctionCount: 2),
      ]
      let yesterday = DailyStorage.dayKey(for: now.addingTimeInterval(-86_400))
      self.availableDayKeys = [today, yesterday]
      let sampleManifest = Self.makePreviewManifest(dayKey: today, now: now, language: language())
      self.todayManifest = sampleManifest
      self.selectedManifest = sampleManifest
    } else {
      self.voiceprintProfiles = VoiceprintStore.shared.allProfiles()
      self.availableDayKeys = DailyStorage.listAvailableDayKeys(
        root: loaded.storageURL, alwaysInclude: today)
      let loadedToday = DailyStorage.loadManifest(root: loaded.storageURL, dayKey: today)
      self.todayManifest = loadedToday
      self.selectedManifest = loadedToday
      startMountObserver()
    }
  }

  deinit {
    if let observer = mountObserver {
      NSWorkspace.shared.notificationCenter.removeObserver(observer)
    }
  }

  func refreshPreviewLanguage(_ language: AppLanguage) {
    guard preview else { return }
    statusDetail = language.text("正在转录实时语音…", "Transcribing live speech…")
    let sample = Self.makePreviewManifest(dayKey: todayDayKey, now: Date(), language: language)
    todayManifest = sample
    selectedManifest = sample
  }

  private static func makePreviewManifest(
    dayKey: String, now: Date, language: AppLanguage
  ) -> DailyManifest {
    DailyManifest(
      dayKey: dayKey,
      segments: [
        DailySegment(
          id: "preview-1", source: .live, sourceDetail: nil,
          startDate: now.addingTimeInterval(-19800), endDate: now.addingTimeInterval(-19400),
          rawDuration: 600, voicedDuration: 240, mergedOffset: 0, mergedDuration: 240,
          transcript: [
            TranscriptLine(
              startOffset: 0, endOffset: 5, wallClock: now.addingTimeInterval(-19800),
              text: language.text(
                "确认了单声道设置和发射器自动切麦方案，插在 CalDigit 扩展坞上信号和电平都很稳定。",
                "Confirmed mono gain and auto mic switching on the CalDigit dock — levels and USB signal look rock-solid."),
              speaker: "Dott")
          ], transcriptError: nil, manualSpeakers: ["Dott"]),
        DailySegment(
          id: "preview-2", source: .internal, sourceDetail: "TX01_MIC002_123015_enh.wav",
          startDate: now.addingTimeInterval(-14400), endDate: now.addingTimeInterval(-14100),
          rawDuration: 900, voicedDuration: 260, mergedOffset: 240, mergedDuration: 260,
          transcript: [
            TranscriptLine(
              startOffset: 0, endOffset: 5, wallClock: now.addingTimeInterval(-14400),
              text: language.text(
                "外出散步产品想法备忘：把每日录音汇总成结构化 Markdown 日报，并自动去重与电脑端重叠的时段。",
                "Outdoor walk memo: merge daily voice notes into structured Markdown journals and auto-deduplicate clips already captured live."),
              speaker: "Dott")
          ], transcriptError: nil),
        DailySegment(
          id: "preview-3", source: .live, sourceDetail: nil,
          startDate: now.addingTimeInterval(-10800), endDate: now.addingTimeInterval(-10500),
          rawDuration: 720, voicedDuration: 210, mergedOffset: 500, mergedDuration: 210,
          transcript: [
            TranscriptLine(
              startOffset: 0, endOffset: 5, wallClock: now.addingTimeInterval(-10800),
              text: language.text(
                "整理豆包 Seed-ASR 2.0、Gemini 3.5 Transcribe 与 OpenAI gpt-transcribe 语音模型选项。",
                "Reviewed ASR engine presets across Apple SpeechAnalyzer, Doubao Seed-ASR 2.0, Gemini 3.5 Transcribe, and OpenAI gpt-transcribe."))
          ], transcriptError: nil),
        DailySegment(
          id: "preview-4", source: .systemAudio, sourceDetail: nil,
          startDate: now.addingTimeInterval(-7200), endDate: now.addingTimeInterval(-6920),
          rawDuration: 660, voicedDuration: 185, mergedOffset: 710, mergedDuration: 185,
          transcript: [
            TranscriptLine(
              startOffset: 0, endOffset: 11, wallClock: now.addingTimeInterval(-7200),
              text: language.text(
                "这周版本重点是把电脑系统音频人声也接进来，开会戴耳机也能完整记下对方说的重点。",
                "This release adds CoreAudio system speech capture so remote voices on calls are recorded whether you wear headphones or use speakers."),
              speaker: "Alex"),
            TranscriptLine(
              startOffset: 12, endOffset: 23, wallClock: now.addingTimeInterval(-7188),
              text: language.text(
                "同意，纯背景音乐和提示音自动过滤掉，时间线里用独立标签标出电脑音频就行。",
                "Agreed — excluding Spotify and Apple Music automatically while tagging system audio separately keeps the timeline super clean."),
              speaker: "speaker_1"),
          ], transcriptError: nil),
        DailySegment(
          id: "preview-5", source: .live, sourceDetail: nil,
          startDate: now.addingTimeInterval(-3600), endDate: now.addingTimeInterval(-3360),
          rawDuration: 540, voicedDuration: 155, mergedOffset: 895, mergedDuration: 155,
          transcript: [
            TranscriptLine(
              startOffset: 0, endOffset: 5, wallClock: now.addingTimeInterval(-3600),
              text: language.text(
                "优化语音端点检测：扩大 120–5200Hz 人声带通并拉长前后留白，避免说话首尾几个字被裁掉。",
                "Tuned neural speech gating and pre-roll padding so leading and trailing words never get clipped during natural pauses."))
          ], transcriptError: nil),
        DailySegment(
          id: "preview-6", source: .systemAudio, sourceDetail: nil,
          startDate: now.addingTimeInterval(-1800), endDate: now.addingTimeInterval(-1540),
          rawDuration: 480, voicedDuration: 132, mergedOffset: 1050, mergedDuration: 132,
          transcript: [
            TranscriptLine(
              startOffset: 0, endOffset: 12, wallClock: now.addingTimeInterval(-1800),
              text: language.text(
                "背景音乐下的人声过滤测试已经通过了，音乐再响也不会误触。",
                "Loudspeaker echo cancellation hit 42 dB ERLE — background music stays silent while your lapel mic still picks up double-talk."),
              speaker: "Alex"),
            TranscriptLine(
              startOffset: 13, endOffset: 24, wallClock: now.addingTimeInterval(-1787),
              text: language.text(
                "那接下来把豆包和 Gemini 的说话人识别接进来，方便开会时区分不同人。",
                "Awesome. On-device CoreML voiceprints now match at 140 segments/sec on ANE and continuously calibrate whenever you confirm or correct a label."),
              speaker: "Dott"),
            TranscriptLine(
              startOffset: 25, endOffset: 38, wallClock: now.addingTimeInterval(-1775),
              text: language.text(
                "没问题，时间线展开后按角色配色展示，复制和总结都会带上说话人标签。",
                "Looks super clear — every expanded turn keeps its speaker badge, inline audio playback, and flows straight into the daily Markdown summary."),
              speaker: "speaker_2"),
          ], transcriptError: nil, manualSpeakers: ["Dott"]),
        DailySegment(
          id: "preview-7", source: .live, sourceDetail: nil,
          startDate: now.addingTimeInterval(-420), endDate: now.addingTimeInterval(-310),
          rawDuration: 360, voicedDuration: 96, mergedOffset: 1182, mergedDuration: 96,
          transcript: [
            TranscriptLine(
              startOffset: 0, endOffset: 14, wallClock: now.addingTimeInterval(-420),
              text: language.text(
                "这版时间线展开后会把连续同一人的话合并成一段，并给不同说话人配上独立颜色标签。",
                "Expanded clips group consecutive turns per speaker with distinct colors and one-click voiceprint calibration."),
              speaker: "Dott"),
            TranscriptLine(
              startOffset: 15, endOffset: 29, wallClock: now.addingTimeInterval(-405),
              text: language.text(
                "看起来非常清晰，总结的时候也能直接分清谁提的观点和谁负责跟进。",
                "Makes it effortless to review action items and who owns each follow-up at the end of the day."),
              speaker: "Alex"),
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
      summaryMarkdown: language.text(
        "### 核心要点\n- 完成 VibeMic 每日录音与系统音频人声采集。",
        "### Key Highlights\n- Shipped loudspeaker echo cancellation, on-device CoreML voiceprint calibration, and system audio speech journaling."),
      summaryUpdatedAt: now.addingTimeInterval(-600))
  }

  var todayDayKey: String { DailyStorage.dayKey(for: Date()) }
  var isViewingToday: Bool { selectedDayKey == todayDayKey }
  var todayMarkdownURL: URL { DailyStorage.markdownURL(root: config.storageURL, dayKey: todayDayKey) }
  var todayMergedAudioURL: URL {
    DailyStorage.mergedAudioURL(root: config.storageURL, dayKey: todayDayKey)
  }
  var selectedMarkdownURL: URL {
    DailyStorage.markdownURL(root: config.storageURL, dayKey: selectedDayKey)
  }
  var selectedMergedAudioURL: URL {
    DailyStorage.mergedAudioURL(root: config.storageURL, dayKey: selectedDayKey)
  }
  var selectedDayDirectoryURL: URL {
    DailyStorage.dayDirectory(root: config.storageURL, dayKey: selectedDayKey)
  }

  var canSelectOlderDay: Bool {
    guard let idx = availableDayKeys.firstIndex(of: selectedDayKey) else { return false }
    return idx + 1 < availableDayKeys.count
  }

  var canSelectNewerDay: Bool {
    guard let idx = availableDayKeys.firstIndex(of: selectedDayKey) else { return false }
    return idx > 0
  }

  func refreshAvailableDays() {
    guard !preview else { return }
    let today = todayDayKey
    var days = DailyStorage.listAvailableDayKeys(root: config.storageURL, alwaysInclude: today)
    if !days.contains(selectedDayKey) {
      days.append(selectedDayKey)
      days.sort(by: >)
    }
    availableDayKeys = days
  }

  func selectDay(_ dayKey: String) {
    guard dayKey != selectedDayKey else { return }
    selectedDayKey = dayKey
    if preview { return }
    refreshAvailableDays()
    selectedManifest = DailyStorage.loadManifest(root: config.storageURL, dayKey: dayKey)
    if dayKey == todayDayKey {
      todayManifest = selectedManifest
    }
  }

  func selectOlderDay() {
    guard let idx = availableDayKeys.firstIndex(of: selectedDayKey),
      idx + 1 < availableDayKeys.count
    else { return }
    selectDay(availableDayKeys[idx + 1])
  }

  func selectNewerDay() {
    guard let idx = availableDayKeys.firstIndex(of: selectedDayKey), idx > 0 else { return }
    selectDay(availableDayKeys[idx - 1])
  }

  func selectToday() {
    selectDay(todayDayKey)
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
    refreshAvailableDays()
    todayManifest = DailyStorage.loadManifest(root: config.storageURL, dayKey: todayDayKey)
    selectedManifest = DailyStorage.loadManifest(root: config.storageURL, dayKey: selectedDayKey)
  }

  // MARK: - Voiceprint Profile Enrollment & Speaker Naming

  func refreshVoiceprintProfiles() {
    guard !preview else { return }
    voiceprintProfiles = VoiceprintStore.shared.allProfiles()
  }

  /// Names, confirms, or corrects a speaker inside a timeline segment AND feeds that explicit user
  /// feedback straight into the continuous calibration engine (positive prototype reinforcement +
  /// negative counter-example & threshold tightening on `oldSpeaker` if changed), then re-evaluates
  /// all non-manual auto-labeled clips across history.
  func assignSpeakerName(
    _ rawName: String,
    toRawSpeaker oldSpeaker: String,
    inSegment segmentID: String,
    dayKey: String
  ) {
    let clean = VoiceprintStore.cleanName(rawName)
    guard !clean.isEmpty else { return }
    let previousCustomName = SpeakerIdentity.customName(for: oldSpeaker)
    let isCorrectionFromOtherName =
      previousCustomName.map { $0.caseInsensitiveCompare(clean) != .orderedSame } ?? false
    let isExplicitConfirm =
      previousCustomName.map { $0.caseInsensitiveCompare(clean) == .orderedSame } ?? false

    if preview {
      var updated = selectedManifest
      if let idx = updated.segments.firstIndex(where: { $0.id == segmentID }),
        let lines = updated.segments[idx].transcript
      {
        updated.segments[idx].transcript = lines.map { line in
          if SpeakerIdentity.normalize(line.speaker) == SpeakerIdentity.normalize(oldSpeaker) {
            return TranscriptLine(
              startOffset: line.startOffset, endOffset: line.endOffset,
              wallClock: line.wallClock, text: line.text, speaker: clean)
          }
          return line
        }
        var locked = updated.segments[idx].manualSpeakers ?? []
        if !locked.contains(where: { $0.caseInsensitiveCompare(clean) == .orderedSame }) {
          locked.append(clean)
        }
        updated.segments[idx].manualSpeakers = locked
      }
      selectedManifest = updated
      if !voiceprintProfiles.contains(where: { $0.name.caseInsensitiveCompare(clean) == .orderedSame }) {
        voiceprintProfiles.append(
          VoiceprintProfile(
            id: UUID().uuidString, name: clean,
            embedding: [Float](repeating: 0.0625, count: 256), sampleCount: 1,
            colorIndex: voiceprintProfiles.count % 6, updatedAt: Date()))
      }
      return
    }

    let root = config.storageURL
    let lang = languageProvider()
    Task { [weak self] in
      guard let self else { return }
      // Step 1: Immediately rename & lock on disk + refresh UI so feedback feels instantaneous.
      let result = await self.pipeline.renameSpeakerInSegment(
        dayKey: dayKey, segmentID: segmentID, oldSpeaker: oldSpeaker, newName: clean,
        embedding: nil, lockAsManual: true, root: root, language: lang)
      await MainActor.run {
        self.publishManifest(result.manifest)
      }

      // Step 2: Obtain clean v2 256-dim WeSpeaker voiceprint (cached or extracted on-demand).
      var cached = result.cachedEmbedding
      if cached == nil,
        let extracted = await self.pipeline.extractSegmentSlice(
          dayKey: dayKey, segmentID: segmentID, root: root)
      {
        defer { try? FileManager.default.removeItem(at: extracted.sliceURL) }
        let lines = extracted.segment.transcript ?? []
        var ranges: [(start: Double, end: Double)] = []
        for (i, line) in lines.enumerated() {
          guard SpeakerIdentity.normalize(line.speaker) == clean else { continue }
          let start = max(0, line.startOffset)
          let end: Double = {
            if line.endOffset > start + 0.05 { return line.endOffset }
            if i + 1 < lines.count, lines[i + 1].startOffset > start + 0.05 {
              return lines[i + 1].startOffset
            }
            return min(extracted.segment.mergedDuration, start + 2.5)
          }()
          ranges.append((start, end))
        }
        if let vp = try? await LocalSpeakerDiarizer.shared.extractSingleSpeakerVoiceprint(
          audioURL: extracted.sliceURL,
          timeRanges: ranges.isEmpty ? nil : ranges,
          minActiveSamples: LocalSpeakerDiarizer.minActiveSamplesForManualEnrollment)
        {
          let fresh = CachedSpeakerEmbedding(
            embedding: vp.embedding, activeSeconds: vp.activeSeconds)
          cached = fresh
          _ = await self.pipeline.renameSpeakerInSegment(
            dayKey: dayKey, segmentID: segmentID, oldSpeaker: clean, newName: clean,
            embedding: fresh, lockAsManual: true, root: root, language: lang)
        }
      }

      // Step 3: Apply continuous calibration (positive reinforcement + negative feedback on oldName)
      // and retroactively re-evaluate auto-labeled historical segments.
      if let cached {
        let feedbackSource =
          isCorrectionFromOtherName ? "correction" : (isExplicitConfirm ? "confirm" : "timeline")
        _ = VoiceprintStore.shared.recordCorrection(
          fromOldName: previousCustomName,
          toNewName: clean,
          embedding: cached.embedding,
          segmentID: segmentID,
          source: feedbackSource)
        let profiles = VoiceprintStore.shared.allProfiles()
        await MainActor.run {
          self.voiceprintProfiles = profiles
          self.diarizerModelState = LocalSpeakerDiarizer.isDownloaded() ? .ready : self.diarizerModelState
          self.scheduleHistoricalVoiceprintBackfill(
            preferredDayKey: dayKey,
            enrolledName: clean,
            correctedFromName: isCorrectionFromOtherName ? previousCustomName : nil,
            confirmedExisting: isExplicitConfirm,
            reevaluateAutoLabeled: true)
        }
      }
    }
  }

  /// Explicitly confirms an auto-labeled speaker on the timeline, locking it and reinforcing
  /// their voiceprint prototype.
  func confirmSpeakerLabel(
    _ speakerName: String,
    inSegment segmentID: String,
    dayKey: String
  ) {
    assignSpeakerName(speakerName, toRawSpeaker: speakerName, inSegment: segmentID, dayKey: dayKey)
  }

  /// Marks an auto-labeled (or mislabeled) speaker as "Not this person" without requiring a new
  /// name: records a hard negative, tightens the rejected profile's threshold, reverts this clip to
  /// generic, and immediately fixes similar auto-mislabeled clips across history.
  func rejectSpeakerLabel(
    _ oldSpeaker: String,
    inSegment segmentID: String,
    dayKey: String
  ) {
    guard let rejectedName = SpeakerIdentity.customName(for: oldSpeaker) else { return }
    if preview {
      var updated = selectedManifest
      if let idx = updated.segments.firstIndex(where: { $0.id == segmentID }),
        let lines = updated.segments[idx].transcript
      {
        let generic = updated.segments[idx].nextAvailableGenericSpeakerKey(excluding: oldSpeaker)
        updated.segments[idx].transcript = lines.map { line in
          if SpeakerIdentity.normalize(line.speaker) == SpeakerIdentity.normalize(oldSpeaker) {
            return TranscriptLine(
              startOffset: line.startOffset, endOffset: line.endOffset,
              wallClock: line.wallClock, text: line.text, speaker: generic)
          }
          return line
        }
      }
      selectedManifest = updated
      return
    }

    let root = config.storageURL
    let lang = languageProvider()
    Task { [weak self] in
      guard let self else { return }
      let result = await self.pipeline.rejectSpeakerInSegment(
        dayKey: dayKey, segmentID: segmentID, oldSpeaker: oldSpeaker, root: root, language: lang)
      await MainActor.run {
        self.publishManifest(result.manifest)
      }

      var cached = result.cachedEmbedding
      if cached == nil,
        let genericKey = result.genericKey,
        let extracted = await self.pipeline.extractSegmentSlice(
          dayKey: dayKey, segmentID: segmentID, root: root)
      {
        defer { try? FileManager.default.removeItem(at: extracted.sliceURL) }
        let lines = extracted.segment.transcript ?? []
        var ranges: [(start: Double, end: Double)] = []
        for (i, line) in lines.enumerated() {
          guard SpeakerIdentity.normalize(line.speaker) == genericKey else { continue }
          let start = max(0, line.startOffset)
          let end: Double = {
            if line.endOffset > start + 0.05 { return line.endOffset }
            if i + 1 < lines.count, lines[i + 1].startOffset > start + 0.05 {
              return lines[i + 1].startOffset
            }
            return min(extracted.segment.mergedDuration, start + 2.5)
          }()
          ranges.append((start, end))
        }
        if let vp = try? await LocalSpeakerDiarizer.shared.extractSingleSpeakerVoiceprint(
          audioURL: extracted.sliceURL,
          timeRanges: ranges.isEmpty ? nil : ranges,
          minActiveSamples: LocalSpeakerDiarizer.minActiveSamplesForManualEnrollment)
        {
          let fresh = CachedSpeakerEmbedding(
            embedding: vp.embedding, activeSeconds: vp.activeSeconds)
          cached = fresh
          _ = await self.pipeline.renameSpeakerInSegment(
            dayKey: dayKey, segmentID: segmentID, oldSpeaker: genericKey, newName: genericKey,
            embedding: fresh, lockAsManual: false, root: root, language: lang)
        }
      }

      if let cached {
        _ = VoiceprintStore.shared.recordCorrection(
          fromOldName: rejectedName,
          toNewName: nil,
          embedding: cached.embedding,
          segmentID: segmentID,
          source: "reject")
        let profiles = VoiceprintStore.shared.allProfiles()
        await MainActor.run {
          self.voiceprintProfiles = profiles
          self.scheduleHistoricalVoiceprintBackfill(
            preferredDayKey: dayKey,
            enrolledName: nil,
            correctedFromName: rejectedName,
            reevaluateAutoLabeled: true)
        }
      }
    }
  }

  /// Records a 5-second live microphone sample, extracts a WeSpeaker voiceprint on-device, and
  /// enrolls the named speaker directly into `VoiceprintStore`.
  func enrollVoiceprintFromMic(name rawName: String) {
    let clean = VoiceprintStore.cleanName(rawName)
    let lang = languageProvider()
    guard !clean.isEmpty else {
      voiceprintError = lang.text("请先输入说话人名称", "Enter a speaker name first")
      return
    }
    guard !isRecordingVoiceprint && !isProcessingVoiceprint else { return }
    voiceprintError = nil

    if preview {
      if !voiceprintProfiles.contains(where: { $0.name.caseInsensitiveCompare(clean) == .orderedSame }) {
        voiceprintProfiles.append(
          VoiceprintProfile(
            id: UUID().uuidString, name: clean,
            embedding: [Float](repeating: 0.0625, count: 256), sampleCount: 1,
            colorIndex: voiceprintProfiles.count % 6, updatedAt: Date()))
      }
      return
    }

    let status = AVCaptureDevice.authorizationStatus(for: .audio)
    if status != .authorized {
      requestMicrophoneAccess()
      voiceprintError = lang.text("请先授予麦克风权限", "Please grant Microphone access first")
      return
    }

    isRecordingVoiceprint = true
    voiceprintRecordProgress = 0
    voiceprintRecordLevel = 0
    let preferredDev = MicInput.receiverDeviceID()

    voiceprintRecorder.start(
      durationSeconds: 5.0,
      preferredDeviceID: preferredDev,
      onProgress: { [weak self] progress, level in
        DispatchQueue.main.async {
          guard let self, self.isRecordingVoiceprint else { return }
          self.voiceprintRecordProgress = progress
          self.voiceprintRecordLevel = level
        }
      },
      onComplete: { [weak self] result in
        DispatchQueue.main.async {
          guard let self else { return }
          self.isRecordingVoiceprint = false
          self.voiceprintRecordLevel = 0
          switch result {
          case .failure(let err):
            self.voiceprintRecordProgress = 0
            self.voiceprintError = err.localizedDescription
          case .success(let wavURL):
            self.isProcessingVoiceprint = true
            let activeDay = self.selectedDayKey
            Task { [weak self] in
              defer { try? FileManager.default.removeItem(at: wavURL) }
              guard let self else { return }
              do {
                let extractedVP = try await LocalSpeakerDiarizer.shared
                  .extractSingleSpeakerVoiceprint(
                    audioURL: wavURL,
                    minActiveSamples: LocalSpeakerDiarizer.minActiveSamplesForMatching,
                    onProgress: { [weak self] pct in
                      DispatchQueue.main.async {
                        self?.diarizerModelState = pct >= 1.0 ? .ready : .downloading(pct)
                      }
                    })
                guard let vp = extractedVP else {
                  throw NSError(
                    domain: "VibeMic.Voiceprint", code: 3,
                    userInfo: [
                      NSLocalizedDescriptionKey: lang.text(
                        "未检测到清晰语音，请靠近麦克风重试",
                        "No clear speech detected — speak closer to the mic and retry")
                    ])
                }
                _ = VoiceprintStore.shared.enroll(name: clean, embedding: vp.embedding, source: "mic")
                let profiles = VoiceprintStore.shared.allProfiles()
                await MainActor.run {
                  self.isProcessingVoiceprint = false
                  self.voiceprintRecordProgress = 0
                  self.diarizerModelState = .ready
                  self.voiceprintProfiles = profiles
                  self.scheduleHistoricalVoiceprintBackfill(
                    preferredDayKey: activeDay, enrolledName: clean, reevaluateAutoLabeled: true)
                }
              } catch {
                await MainActor.run {
                  self.isProcessingVoiceprint = false
                  self.voiceprintRecordProgress = 0
                  self.voiceprintError = error.localizedDescription
                }
              }
            }
          }
        }
      })
  }

  func cancelVoiceprintRecording() {
    voiceprintRecorder.cancel()
    isRecordingVoiceprint = false
    voiceprintRecordProgress = 0
    voiceprintRecordLevel = 0
  }

  /// Retroactively matches & re-calibrates saved voiceprints across the currently viewed day FIRST
  /// (for immediate timeline feedback) and then across every other historical day on disk, extracting
  /// and caching missing clean v2 WeSpeaker embeddings directly from `<dayKey>-merged.m4a`.
  func scheduleHistoricalVoiceprintBackfill(
    preferredDayKey: String,
    enrolledName: String?,
    correctedFromName: String? = nil,
    confirmedExisting: Bool = false,
    reevaluateAutoLabeled: Bool = true
  ) {
    guard !preview else { return }
    let root = config.storageURL
    let lang = languageProvider()
    let today = todayDayKey
    let allDays = DailyStorage.listAvailableDayKeys(root: root, alwaysInclude: today)
    var orderedDays: [String] = []
    for candidate in [preferredDayKey, selectedDayKey] + allDays {
      if !orderedDays.contains(candidate) {
        orderedDays.append(candidate)
      }
    }

    runPipelineJob(initialPhase: .diarizing) { [weak self] in
      guard let self else { return }
      let profiles = VoiceprintStore.shared.allProfiles()
      guard !profiles.isEmpty else { return }

      var totalMatched = 0
      for (idx, day) in orderedDays.enumerated() {
        await MainActor.run {
          self.setActivePhase(
            .diarizing,
            detail: orderedDays.count > 1
              ? lang.text(
                "正在按声纹校准历史记录 (\(day) · \(idx + 1)/\(orderedDays.count))…",
                "Calibrating historical voiceprints (\(day) · \(idx + 1)/\(orderedDays.count))…")
              : lang.text("正在按声纹校准历史说话人…", "Calibrating historical speakers by voiceprint…"))
        }

        // Fast pass (< 5 ms): pure in-memory vector sync across all segments already cached in v2 `.voiceprints.json`.
        let fast = await self.pipeline.applyVoiceprintsAndEmbeddings(
          dayKey: day, extractedEmbeddings: [:], profiles: profiles,
          reevaluateAutoLabeled: reevaluateAutoLabeled, root: root, language: lang)
        if fast.matchedSegmentCount > 0 {
          totalMatched += fast.matchedSegmentCount
          await MainActor.run { self.publishManifest(fast.manifest) }
        }

        // Parallel 4-worker ANE pass (~140 segs/sec): extracts & permanently caches any uncached
        // historical clips in progressive 24-segment batches so the timeline updates live.
        let existingCache = DayEmbeddingCache.load(root: root, dayKey: day)
        let mergedURL = DailyStorage.mergedAudioURL(root: root, dayKey: day)
        _ = try? await LocalSpeakerDiarizer.shared.extractMissingDayEmbeddings(
          mergedAudioURL: mergedURL,
          segments: fast.manifest.segments,
          existingCache: existingCache,
          includeAutoLabeled: reevaluateAutoLabeled,
          batchSize: 24,
          onBatch: { batchMap in
            let updated = await self.pipeline.applyVoiceprintsAndEmbeddings(
              dayKey: day, extractedEmbeddings: batchMap, profiles: profiles,
              reevaluateAutoLabeled: reevaluateAutoLabeled, root: root, language: lang)
            await MainActor.run {
              if updated.matchedSegmentCount > 0 {
                totalMatched += updated.matchedSegmentCount
              }
              self.publishManifest(updated.manifest)
            }
          })
      }

      let matchedCount = totalMatched
      await MainActor.run {
        if let from = correctedFromName, let to = enrolledName {
          if matchedCount > 0 {
            self.showNotice(
              lang.text(
                "已校准「\(from)」→「\(to)」，并同步修正 \(matchedCount) 处历史片段",
                "Calibrated \(from) → \(to) and updated \(matchedCount) historical clip(s)"))
          } else {
            self.showNotice(
              lang.text(
                "已记住「\(to)」并校准「\(from)」的声纹边界",
                "Saved \(to) and calibrated \(from)'s voiceprint boundary"))
          }
        } else if let from = correctedFromName, enrolledName == nil {
          if matchedCount > 0 {
            self.showNotice(
              lang.text(
                "已校准「不是 \(from)」，并自动撤销 \(matchedCount) 处误判片段",
                "Recorded negative feedback for \(from) and cleared \(matchedCount) clip(s)"))
          } else {
            self.showNotice(
              lang.text(
                "已校准「不是 \(from)」，后续将避免把此声音误判为 \(from)",
                "Recorded negative feedback — future clips of this voice won't match \(from)"))
          }
        } else if let name = enrolledName {
          if confirmedExisting {
            if matchedCount > 0 {
              self.showNotice(
                lang.text(
                  "已强化「\(name)」的声纹，并同步更新 \(matchedCount) 处历史片段",
                  "Reinforced \(name)'s voiceprint and updated \(matchedCount) historical clip(s)"))
            } else {
              self.showNotice(
                lang.text(
                  "已确认并强化「\(name)」的声纹",
                  "Confirmed and reinforced \(name)'s voiceprint"))
            }
          } else if matchedCount > 0 {
            self.showNotice(
              lang.text(
                "已记住「\(name)」的音色，并自动命名 \(matchedCount) 处历史片段",
                "Saved voiceprint for \(name) and labeled \(matchedCount) historical clip(s)"))
          } else {
            self.showNotice(
              lang.text(
                "已记住「\(name)」的音色，后续录音将自动识别",
                "Saved voiceprint for \(name) — auto-recognized going forward"))
          }
        } else if matchedCount > 0 {
          self.showNotice(
            lang.text(
              "已按声纹校准 \(matchedCount) 处历史片段",
              "Calibrated \(matchedCount) historical clip(s) by voiceprint"))
        }
      }
    }
  }

  func renameVoiceprintProfile(id: String, newName rawName: String) {
    let clean = VoiceprintStore.cleanName(rawName)
    guard !clean.isEmpty else { return }
    let oldName = voiceprintProfiles.first(where: { $0.id == id })?.name
    if preview {
      if let idx = voiceprintProfiles.firstIndex(where: { $0.id == id }) {
        voiceprintProfiles[idx].name = clean
      }
      return
    }
    _ = VoiceprintStore.shared.rename(id: id, newName: clean)
    voiceprintProfiles = VoiceprintStore.shared.allProfiles()
    if let oldName, oldName != clean {
      let root = config.storageURL
      let lang = languageProvider()
      let allDays = DailyStorage.listAvailableDayKeys(root: root, alwaysInclude: todayDayKey)
      Task { [weak self] in
        guard let self else { return }
        for day in allDays {
          let updated = await self.pipeline.renameSpeakerAcrossDay(
            dayKey: day, oldName: oldName, newName: clean, root: root, language: lang)
          await MainActor.run { self.publishManifest(updated) }
        }
      }
    }
  }

  func deleteVoiceprintProfile(id: String) {
    if preview {
      voiceprintProfiles.removeAll { $0.id == id }
      return
    }
    VoiceprintStore.shared.delete(id: id)
    voiceprintProfiles = VoiceprintStore.shared.allProfiles()
  }

  private func publishManifest(_ manifest: DailyManifest) {
    refreshAvailableDays()
    if manifest.dayKey == todayDayKey {
      todayManifest = manifest
    }
    if manifest.dayKey == selectedDayKey {
      selectedManifest = manifest
    }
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

  func summarizeSelectedDay(forceRetranscribe: Bool = false) {
    guard !preview else { return }
    scheduleSummarize(
      dayKey: selectedDayKey, forceRetranscribe: forceRetranscribe, forceSummarize: true)
  }

  func openTodayMarkdown() {
    openMarkdown(forDayKey: todayDayKey)
  }

  func openSelectedMarkdown() {
    openMarkdown(forDayKey: selectedDayKey)
  }

  private func openMarkdown(forDayKey day: String) {
    guard !preview else { return }
    let root = config.storageURL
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

  /// Opens the currently selected day's folder (`<root>/<YYYY-MM-DD>/`), creating or falling back
  /// cleanly to `<root>` if no files exist for that date yet.
  func openSelectedFolder() {
    guard !preview else { return }
    let dayDir = DailyStorage.dayDirectory(root: config.storageURL, dayKey: selectedDayKey)
    if FileManager.default.fileExists(atPath: dayDir.path) {
      NSWorkspace.shared.open(dayDir)
    } else {
      openStorageFolder()
    }
  }

  func shutdown(_ done: @escaping @MainActor () -> Void) {
    retryCaptureWork?.cancel()
    retryCaptureWork = nil
    voiceprintRecorder.cancel()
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
        self.publishManifest(manifest)
        if markDay != nowDay && self.config.autoSummarize {
          self.activeCaptureDayKey = nowDay
          self.scheduleSummarize(dayKey: markDay, forceRetranscribe: false, forceSummarize: false)
        }
      }
    }
  }

  private func handleCompletedChunk(_ chunk: CompletedLiveChunk, source: RecordingSource) {
    sessionHadChunks = true
    let chunkDay = DailyStorage.dayKey(for: chunk.startDate)
    activeCaptureDayKey = chunkDay
    let cfg = config
    let lang = languageProvider()
    let priorIDs = Set(
      DailyStorage.loadManifest(root: cfg.storageURL, dayKey: chunkDay).segments.map(\.id))
    let hasSavedVoiceprints = !VoiceprintStore.shared.allProfiles().isEmpty
    runPipelineJob(initialPhase: .transcribing) { [weak self] in
      guard let self else { return }
      let manifest = await self.pipeline.ingestLiveChunk(
        chunk, source: source, config: cfg, language: lang
      ) { [weak self] update in
        DispatchQueue.main.async { self?.apply(update) }
      }
      await MainActor.run {
        self.publishManifest(manifest)
      }
      if cfg.enableSpeakerDiarization {
        let dayCache = DayEmbeddingCache.load(root: cfg.storageURL, dayKey: manifest.dayKey)
        let newIDs = manifest.segments
          .filter { seg in
            guard !priorIDs.contains(seg.id), !seg.fullText.isEmpty else { return false }
            let alreadyCached = !(dayCache[seg.id] ?? [:]).isEmpty
            // Skip post-pass when parallel recording-time diarization already ran and cached embeddings.
            if alreadyCached { return false }
            return !seg.hasSpeakers || (hasSavedVoiceprints && seg.hasGenericSpeakers)
          }
          .map(\.id)
        if !newIDs.isEmpty {
          await MainActor.run {
            self.scheduleAsyncDiarization(dayKey: manifest.dayKey, segmentIDs: newIDs)
          }
        }
      }
    }
  }

  /// Runs on-device CoreML Pyannote + WeSpeaker speaker diarization and voiceprint matching
  /// asynchronously off-actor so live transcription is never delayed while names backfill smoothly.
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
    let savedProfiles = VoiceprintStore.shared.allProfiles()
    let targets: [String] = {
      if let segmentIDs { return segmentIDs }
      return current.segments
        .filter { seg in
          guard !seg.fullText.isEmpty else { return false }
          return !seg.hasSpeakers || (!savedProfiles.isEmpty && seg.hasGenericSpeakers)
        }
        .map(\.id)
    }()
    guard !targets.isEmpty else { return }

    let report: @Sendable (DailyPipelineActor.ProgressUpdate) -> Void = { [weak self] update in
      DispatchQueue.main.async { self?.apply(update) }
    }

    for (pos, segID) in targets.enumerated() {
      guard
        let extracted = await pipeline.extractSegmentForDiarization(
          dayKey: dayKey, segmentID: segID, allowVoiceprintNamingOnly: !savedProfiles.isEmpty,
          root: root)
      else { continue }
      defer { try? FileManager.default.removeItem(at: extracted.sliceURL) }

      let statusText =
        targets.count > 1
        ? lang.text(
          "正在识别说话人 (\(pos + 1)/\(targets.count))…",
          "Identifying speakers (\(pos + 1)/\(targets.count))…")
        : lang.text("正在识别说话人…", "Identifying speakers…")
      report(
        DailyPipelineActor.ProgressUpdate(
          phase: .diarizing, status: statusText, dayKey: dayKey, manifest: nil, error: nil))

      let progressHandler: @Sendable (Double) -> Void = { [weak self] pct in
        DispatchQueue.main.async {
          guard let self else { return }
          self.diarizerModelState = pct >= 1.0 ? .ready : .downloading(pct)
          if pct < 1.0 {
            self.setActivePhase(
              .diarizing,
              detail: lang.text(
                "首次下载声纹模型 (\(Int((pct * 100).rounded()))%)…",
                "Downloading voiceprint model (\(Int((pct * 100).rounded()))%)…"))
          }
        }
      }

      do {
        let attributed: [TranscriptLine]
        let embeddings: [String: CachedSpeakerEmbedding]
        if extracted.needsFullDiarization {
          let res = try await LocalSpeakerDiarizer.shared.attributeSpeakersWithVoiceprints(
            to: extracted.lines, audioURL: extracted.sliceURL, profiles: savedProfiles,
            onProgress: progressHandler)
          attributed = res.lines
          embeddings = res.speakerEmbeddings
        } else {
          let res = try await LocalSpeakerDiarizer.shared.identifyNamedSpeakers(
            in: extracted.lines, audioURL: extracted.sliceURL, profiles: savedProfiles,
            onProgress: progressHandler)
          attributed = res.lines
          embeddings = res.speakerEmbeddings
        }
        await MainActor.run { self.diarizerModelState = .ready }
        let updated = await pipeline.commitDiarizedLines(
          dayKey: dayKey, segmentID: segID, lines: attributed, speakerEmbeddings: embeddings,
          root: root, language: lang, report: report)
        await MainActor.run {
          self.publishManifest(updated)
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
        self.publishManifest(afterTx)
      }

      // Step 1.5 (off-actor CoreML ANE): backfill speaker labels & voiceprint names.
      if cfg.enableSpeakerDiarization {
        let hasProfiles = !VoiceprintStore.shared.allProfiles().isEmpty
        let needsWork = afterTx.segments
          .filter { seg in
            guard !seg.fullText.isEmpty else { return false }
            return !seg.hasSpeakers || (hasProfiles && seg.hasGenericSpeakers)
          }
          .map(\.id)
        if !needsWork.isEmpty {
          await self.runLocalDiarizationPass(
            dayKey: dayKey, segmentIDs: needsWork, config: cfg, language: lang)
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
        self.publishManifest(finalManifest)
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
    if let manifest = update.manifest {
      publishManifest(manifest)
    }
  }
}
