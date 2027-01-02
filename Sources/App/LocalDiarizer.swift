import AVFoundation
import Accelerate
import CoreML
import Foundation

nonisolated enum LocalDiarizerModelState: Equatable, Sendable {
  case notDownloaded
  case downloading(Double)
  case ready
  case failed(String)
}

nonisolated struct DiarizedSpan: Equatable, Sendable {
  let start: Double
  let end: Double
  let speaker: String

  var duration: Double { max(0, end - start) }
}

nonisolated struct DiarizationOutput: Equatable, Sendable {
  let spans: [DiarizedSpan]
  /// Weighted L2-normalized 256-dim WeSpeaker embedding per speaker label (`spk_1`, `spk_2`, ...).
  let speakerEmbeddings: [String: [Float]]
  /// Active speech seconds backing each speaker embedding (for short-clip threshold calibration).
  let speakerActiveSeconds: [String: Double]

  init(
    spans: [DiarizedSpan],
    speakerEmbeddings: [String: [Float]],
    speakerActiveSeconds: [String: Double] = [:]
  ) {
    self.spans = spans
    self.speakerEmbeddings = speakerEmbeddings
    self.speakerActiveSeconds = speakerActiveSeconds
  }
}

nonisolated struct ExtractedVoiceprint: Equatable, Sendable {
  let embedding: [Float]
  let activeSeconds: Double
}

nonisolated enum LocalDiarizerError: LocalizedError, Sendable {
  case downloadFailed(String)
  case invalidModelOutput(String)
  case audioLoadFailed(String)

  var errorDescription: String? {
    switch self {
    case .downloadFailed(let msg): "声纹模型下载失败：\(msg)"
    case .invalidModelOutput(let msg): "声纹模型输出异常：\(msg)"
    case .audioLoadFailed(let msg): "无法读取音频文件：\(msg)"
    }
  }
}

/// On-device CoreML neural speaker diarization powered by Pyannote Segmentation 3.0
/// (`pyannote_segmentation.mlmodelc`, 5.5 MiB) + WeSpeaker ResNet34-LM (`wespeaker_v2.mlmodelc`, 7.6 MiB).
/// Runs asynchronously on Apple Neural Engine (ANE) / CPU — zero cloud cost, zero privacy leak,
/// and works seamlessly as a post-transcription speaker attribution pass for Doubao Streaming & Apple Offline.
actor LocalSpeakerDiarizer {
  static let shared = LocalSpeakerDiarizer()

  private struct ModelManifest {
    let folderName: String
    let files: [(relativePath: String, expectedBytes: Int64)]
  }

  private static let manifests: [ModelManifest] = [
    ModelManifest(
      folderName: "pyannote_segmentation.mlmodelc",
      files: [
        ("analytics/coremldata.bin", 243),
        ("coremldata.bin", 316),
        ("metadata.json", 1_763),
        ("model.mil", 29_490),
        ("weights/weight.bin", 5_734_720),
      ]),
    ModelManifest(
      folderName: "wespeaker_v2.mlmodelc",
      files: [
        ("analytics/coremldata.bin", 243),
        ("coremldata.bin", 359),
        ("metadata.json", 2_738),
        ("model.mil", 706_900),
        ("weights/weight.bin", 7_243_904),
      ]),
  ]

  private static let totalDownloadBytes: Int64 = manifests
    .flatMap(\.files)
    .reduce(0) { $0 + $1.expectedBytes }

  private static let baseURLs: [String] = [
    "https://huggingface.co/FluidInference/speaker-diarization-coreml/resolve/main",
    "https://hf-mirror.com/FluidInference/speaker-diarization-coreml/resolve/main",
  ]

  private static let sampleRate: Double = 16_000
  private static let windowSamples: Int = 160_000  // 10.0s @ 16 kHz
  private static let hopSamples: Int = 80_000      // 5.0s hop (50% overlap)
  private static let numFrames: Int = 589
  private static let numLocalSpeakers: Int = 3
  private static let frameStepSeconds: Double = 10.0 / 589.0
  private static let minActiveCleanFrames: Int = 14  // ~0.24s clean single-speaker speech

  /// Minimum active speech required for reliable automatic voiceprint matching (~0.85s @ 16 kHz).
  /// Very short utterances ("嗯", "好的") have high WeSpeaker variance and stay generic to prevent
  /// false attribution to an existing speaker profile.
  static let minActiveSamplesForMatching: Int = 13_600

  /// Minimum active speech allowed when the user explicitly confirms/enrolls a clip (~0.50s @ 16 kHz).
  static let minActiveSamplesForManualEnrollment: Int = 8_000

  /// Cosine distance threshold (1 - cosSim) for merging embeddings into the same speaker within a clip.
  /// Calibrated on active-speech tiled WeSpeaker v2 embeddings (same speaker: 0.10–0.28, different: 0.40–0.98).
  static let defaultCosineDistanceThreshold: Float = 0.42

  private static let powerset: [[Int]] = [
    [],
    [0],
    [1],
    [2],
    [0, 1],
    [0, 2],
    [1, 2],
  ]

  private var segmentationModel: MLModel?
  private var embeddingModel: MLModel?
  private var activeDownloadTask: Task<Void, Error>?

  static var modelsRootURL: URL {
    let appSupport =
      FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
      ?? FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support", isDirectory: true)
    return appSupport
      .appendingPathComponent("VibeMic", isDirectory: true)
      .appendingPathComponent("Models", isDirectory: true)
      .appendingPathComponent("SpeakerDiarization", isDirectory: true)
  }

  static func isDownloaded(in root: URL = modelsRootURL) -> Bool {
    let fm = FileManager.default
    for m in manifests {
      let dir = root.appendingPathComponent(m.folderName, isDirectory: true)
      for file in m.files {
        let url = dir.appendingPathComponent(file.relativePath)
        guard let attrs = try? fm.attributesOfItem(atPath: url.path),
          let size = attrs[.size] as? NSNumber,
          size.int64Value > 0
        else { return false }
      }
    }
    return true
  }

  func ensureModelsLoaded(
    root: URL = modelsRootURL,
    onProgress: (@Sendable (Double) -> Void)? = nil
  ) async throws {
    if segmentationModel != nil && embeddingModel != nil { return }
    if !Self.isDownloaded(in: root) {
      try await downloadModels(to: root, onProgress: onProgress)
    }
    let cfg = MLModelConfiguration()
    cfg.computeUnits = .all
    let segURL = root.appendingPathComponent("pyannote_segmentation.mlmodelc", isDirectory: true)
    let embURL = root.appendingPathComponent("wespeaker_v2.mlmodelc", isDirectory: true)
    segmentationModel = try MLModel(contentsOf: segURL, configuration: cfg)
    embeddingModel = try MLModel(contentsOf: embURL, configuration: cfg)
  }

  func downloadModels(
    to root: URL = modelsRootURL,
    onProgress: (@Sendable (Double) -> Void)? = nil
  ) async throws {
    if Self.isDownloaded(in: root) {
      onProgress?(1.0)
      return
    }
    if let existing = activeDownloadTask {
      try await existing.value
      onProgress?(1.0)
      return
    }

    let task = Task<Void, Error> {
      let fm = FileManager.default
      try fm.createDirectory(at: root, withIntermediateDirectories: true)
      let staging = root.appendingPathComponent(".staging-\(UUID().uuidString)", isDirectory: true)
      defer { try? fm.removeItem(at: staging) }
      try fm.createDirectory(at: staging, withIntermediateDirectories: true)

      var downloadedBytes: Int64 = 0
      onProgress?(0.01)

      for m in Self.manifests {
        let modelDir = staging.appendingPathComponent(m.folderName, isDirectory: true)
        for file in m.files {
          let dst = modelDir.appendingPathComponent(file.relativePath)
          try fm.createDirectory(
            at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
          let data = try await Self.fetchWithMirrors(
            relativePath: "\(m.folderName)/\(file.relativePath)")
          guard !data.isEmpty else {
            throw LocalDiarizerError.downloadFailed("Empty payload for \(file.relativePath)")
          }
          try data.write(to: dst, options: .atomic)
          downloadedBytes += Int64(data.count)
          let pct = min(0.98, Double(downloadedBytes) / Double(max(1, Self.totalDownloadBytes)))
          onProgress?(pct)
        }
      }

      // Atomically install each compiled .mlmodelc bundle.
      for m in Self.manifests {
        let src = staging.appendingPathComponent(m.folderName, isDirectory: true)
        let dst = root.appendingPathComponent(m.folderName, isDirectory: true)
        if fm.fileExists(atPath: dst.path) {
          try fm.removeItem(at: dst)
        }
        try fm.moveItem(at: src, to: dst)
      }
      onProgress?(1.0)
    }

    activeDownloadTask = task
    defer { activeDownloadTask = nil }
    try await task.value
  }

  private static func fetchWithMirrors(relativePath: String) async throws -> Data {
    var lastError: Error = LocalDiarizerError.downloadFailed("No mirror available")
    for base in baseURLs {
      guard let url = URL(string: "\(base)/\(relativePath)") else { continue }
      var req = URLRequest(url: url)
      req.timeoutInterval = 120
      req.setValue("VibeMic/0.3", forHTTPHeaderField: "User-Agent")
      do {
        let (data, response) = try await URLSession.shared.data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if (200..<300).contains(code), !data.isEmpty {
          return data
        }
        lastError = LocalDiarizerError.downloadFailed("HTTP \(code) from \(url.host ?? base)")
      } catch {
        lastError = error
      }
    }
    throw lastError
  }

  // MARK: - Full Audio Diarization

  /// Diarizes an audio file on-device and returns chronological speaker spans (`spk_1`, `spk_2`, ...).
  func diarize(
    audioURL: URL,
    cosineThreshold: Float = defaultCosineDistanceThreshold,
    onProgress: (@Sendable (Double) -> Void)? = nil
  ) async throws -> [DiarizedSpan] {
    try await diarizeDetailed(
      audioURL: audioURL, cosineThreshold: cosineThreshold, onProgress: onProgress
    ).spans
  }

  /// Diarizes an audio file on-device and returns both chronological spans and per-speaker 256-dim
  /// L2-normalized WeSpeaker voiceprint centroids.
  func diarizeDetailed(
    audioURL: URL,
    cosineThreshold: Float = defaultCosineDistanceThreshold,
    onProgress: (@Sendable (Double) -> Void)? = nil
  ) async throws -> DiarizationOutput {
    try await ensureModelsLoaded(onProgress: onProgress)
    guard let segModel = segmentationModel, let embModel = embeddingModel else {
      throw LocalDiarizerError.invalidModelOutput("Models failed to load")
    }
    let samples = try Self.loadMono16kFloat(from: audioURL)
    return try runPipeline(
      samples: samples, segModel: segModel, embModel: embModel, cosineThreshold: cosineThreshold)
  }

  /// Diarizes an audio file and aligns discovered speakers onto existing ASR `TranscriptLine`s.
  func attributeSpeakers(
    to lines: [TranscriptLine],
    audioURL: URL,
    cosineThreshold: Float = defaultCosineDistanceThreshold,
    onProgress: (@Sendable (Double) -> Void)? = nil
  ) async throws -> [TranscriptLine] {
    try await attributeSpeakersWithVoiceprints(
      to: lines, audioURL: audioURL, profiles: [], cosineThreshold: cosineThreshold,
      onProgress: onProgress
    ).lines
  }

  /// Diarizes an audio file, aligns speaker spans onto `TranscriptLine`s, matches each speaker's
  /// WeSpeaker voiceprint against saved `profiles`, and returns named lines + cached embeddings.
  func attributeSpeakersWithVoiceprints(
    to lines: [TranscriptLine],
    audioURL: URL,
    profiles: [VoiceprintProfile],
    cosineThreshold: Float = defaultCosineDistanceThreshold,
    onProgress: (@Sendable (Double) -> Void)? = nil
  ) async throws -> (lines: [TranscriptLine], speakerEmbeddings: [String: CachedSpeakerEmbedding]) {
    guard !lines.isEmpty else { return (lines, [:]) }
    let output = try await diarizeDetailed(
      audioURL: audioURL, cosineThreshold: cosineThreshold, onProgress: onProgress)
    guard !output.spans.isEmpty else { return (lines, [:]) }
    return Self.applyPrecomputedDiarization(output, to: lines, profiles: profiles)
  }

  /// Extracts a single 256-dim L2-normalized WeSpeaker v2 voiceprint embedding (plus active speech
  /// seconds) from an audio file, optionally restricted to specific `[start, end]` intervals.
  func extractSingleSpeakerVoiceprint(
    audioURL: URL,
    timeRanges: [(start: Double, end: Double)]? = nil,
    minActiveSamples: Int = minActiveSamplesForManualEnrollment,
    onProgress: (@Sendable (Double) -> Void)? = nil
  ) async throws -> ExtractedVoiceprint? {
    try await ensureModelsLoaded(onProgress: onProgress)
    guard let embModel = embeddingModel else {
      throw LocalDiarizerError.invalidModelOutput("Embedding model failed to load")
    }
    let allSamples = try Self.loadMono16kFloat(from: audioURL)
    return try Self.extractVoiceprint(
      fromSamples: allSamples,
      timeRanges: timeRanges,
      embModel: embModel,
      minActiveSamples: minActiveSamples)
  }

  /// Convenience wrapper returning only the 256-dim embedding vector.
  func extractSingleSpeakerEmbedding(
    audioURL: URL,
    timeRanges: [(start: Double, end: Double)]? = nil,
    minActiveSamples: Int = minActiveSamplesForManualEnrollment,
    onProgress: (@Sendable (Double) -> Void)? = nil
  ) async throws -> [Float]? {
    try await extractSingleSpeakerVoiceprint(
      audioURL: audioURL,
      timeRanges: timeRanges,
      minActiveSamples: minActiveSamples,
      onProgress: onProgress
    )?.embedding
  }

  /// Extracts active speech frames using an adaptive energy floor with ±40ms hangover so digital
  /// silence cushions (`VoiceTrimmer` padding), pauses, and steady room noise never dilute WeSpeaker.
  static func extractActiveSpeech(_ samples: [Float]) -> [Float] {
    let frameLen = 320  // 20ms @ 16 kHz
    guard samples.count >= frameLen else { return samples }
    let nFrames = samples.count / frameLen
    var rms = [Float](repeating: 0, count: nFrames)
    samples.withUnsafeBufferPointer { buf in
      guard let base = buf.baseAddress else { return }
      for f in 0..<nFrames {
        var sumSq: Float = 0
        vDSP_svesq(base.advanced(by: f * frameLen), 1, &sumSq, vDSP_Length(frameLen))
        rms[f] = sqrt(sumSq / Float(frameLen))
      }
    }
    let sorted = rms.sorted()
    let p15 = sorted[min(nFrames - 1, Int(Double(nFrames) * 0.15))]
    let p90 = sorted[min(nFrames - 1, Int(Double(nFrames) * 0.90))]
    guard p90 > 0.003 else { return [] }
    let thresh = max(0.006, max(p15 * 2.2, p90 * 0.16))
    var active = [Bool](repeating: false, count: nFrames)
    for f in 0..<nFrames where rms[f] >= thresh {
      let lo = max(0, f - 2)
      let hi = min(nFrames - 1, f + 2)
      for k in lo...hi { active[k] = true }
    }
    var out: [Float] = []
    out.reserveCapacity(samples.count)
    for f in 0..<nFrames where active[f] {
      let start = f * frameLen
      out.append(contentsOf: samples[start..<(start + frameLen)])
    }
    return out
  }

  /// Normalizes active speech loudness to -22 dBFS (`RMS = 0.08`) so lapel mic gain, distance, and
  /// system audio playback volume produce consistent WeSpeaker embeddings.
  static func rmsNormalize(_ samples: [Float], targetRMS: Float = 0.08) -> [Float] {
    guard !samples.isEmpty else { return samples }
    var sumSq: Float = 0
    vDSP_svesq(samples, 1, &sumSq, vDSP_Length(samples.count))
    let rms = sqrt(sumSq / Float(samples.count))
    guard rms > 1e-5 else { return samples }
    let gain = min(15.0, max(0.1, targetRMS / rms))
    var out = [Float](repeating: 0, count: samples.count)
    var g = gain
    vDSP_vsmul(samples, 1, &g, &out, 1, vDSP_Length(samples.count))
    var lo: Float = -0.98
    var hi: Float = 0.98
    vDSP_vclip(out, 1, &lo, &hi, &out, 1, vDSP_Length(out.count))
    return out
  }

  /// Fills the fixed 10.0s (`160,000`-sample) WeSpeaker CoreML input window by cleanly tiling
  /// active speech with a 10ms linear crossfade at repeat boundaries.
  ///
  /// CRITICAL: `wespeaker_v2.mlmodelc` performs utterance-level mean normalization (CMVN) across
  /// ALL 998 fbank frames (`log(mel + eps)`). Zero-padding short clips creates hundreds of `-16`
  /// frames that corrupt the utterance mean and collapse different short clips onto the same vector.
  /// Tiling active speech keeps global CMVN 100% faithful to real speech at any clip duration.
  static func tileToWindow(_ src: [Float], windowCount: Int = windowSamples) -> [Float] {
    guard !src.isEmpty else { return [Float](repeating: 0, count: windowCount) }
    if src.count >= windowCount { return Array(src.prefix(windowCount)) }
    var buf = [Float](repeating: 0, count: windowCount)
    let fade = min(160, src.count / 8)  // 10ms smooth crossfade
    var pos = 0
    var rep = 0
    while pos < windowCount {
      let take = min(src.count, windowCount - pos)
      for i in 0..<take {
        var s = src[i]
        if rep > 0 && i < fade {
          let a = Float(i) / Float(max(1, fade))
          let prevIdx = src.count - fade + i
          s = src[prevIdx] * (1.0 - a) + s * a
        }
        buf[pos + i] = s
      }
      pos += take
      rep += 1
    }
    return buf
  }

  /// Thread-safe pure WeSpeaker v2 voiceprint extractor operating directly on 16 kHz mono samples.
  /// Strips silence via adaptive VAD, RMS-normalizes loudness, tiles each <= 10s speech chunk to
  /// avoid global CMVN zero-padding corruption, and averages up to 3 chunks (30s active speech).
  private static func extractVoiceprint(
    fromSamples allSamples: [Float],
    timeRanges: [(start: Double, end: Double)]? = nil,
    embModel: MLModel,
    minActiveSamples: Int = minActiveSamplesForMatching
  ) throws -> ExtractedVoiceprint? {
    let rawSlice: [Float]
    if let ranges = timeRanges, !ranges.isEmpty {
      var collected: [Float] = []
      for r in ranges {
        let s = max(0, min(allSamples.count, Int((r.start * Self.sampleRate).rounded())))
        let e = max(s, min(allSamples.count, Int((r.end * Self.sampleRate).rounded())))
        if e > s {
          collected.append(contentsOf: allSamples[s..<e])
        }
      }
      rawSlice = collected.count >= 4_000 ? collected : allSamples
    } else {
      rawSlice = allSamples
    }
    guard rawSlice.count >= 4_000 else { return nil }

    let active = Self.extractActiveSpeech(rawSlice)
    let activeSamples = active.count >= 4_000 ? active : []
    guard activeSamples.count >= max(4_000, minActiveSamples) else { return nil }
    let activeSeconds = Double(activeSamples.count) / Self.sampleRate

    let normalized = Self.rmsNormalize(activeSamples)
    let fullMasks = Array(
      repeating: [Float](repeating: 1.0, count: Self.numFrames),
      count: Self.numLocalSpeakers)

    // Process up to 3 chunks of 10s active speech (max 30s) and weight-average their L2 embeddings.
    var accum: [Float]?
    var totalWeight: Float = 0
    var cursor = 0
    var chunks = 0
    while cursor < normalized.count && chunks < 3 {
      let end = min(normalized.count, cursor + Self.windowSamples)
      let validCount = end - cursor
      // Skip tiny tail fragments (< 1.5s) once we already have a full 10s chunk.
      if chunks > 0 && validCount < 24_000 { break }
      let slice = Array(normalized[cursor..<end])
      let tiled = Self.tileToWindow(slice, windowCount: Self.windowSamples)
      let embs = try Self.runEmbeddingStatic(chunk: tiled, masks: fullMasks, model: embModel)
      if let norm = Self.l2Normalize(embs[0]) {
        let w = Float(validCount)
        if var cur = accum {
          for d in 0..<cur.count { cur[d] += norm[d] * w }
          accum = cur
        } else {
          accum = norm.map { $0 * w }
        }
        totalWeight += w
      }
      cursor += Self.windowSamples
      chunks += 1
    }
    guard let summed = accum, totalWeight > 0, let finalVec = Self.l2Normalize(summed) else {
      return nil
    }
    return ExtractedVoiceprint(embedding: finalVec, activeSeconds: activeSeconds)
  }

  /// Parallel 4-worker ANE batch extractor for historical backfill & re-calibration: opens independent
  /// `AVAudioFile` handles per worker, runs thread-safe `MLModel.prediction` concurrently (~140 segs/sec
  /// on Apple Silicon ANE), and streams progressive batches via `onBatch` so the timeline updates live.
  func extractMissingDayEmbeddings(
    mergedAudioURL: URL,
    segments: [DailySegment],
    existingCache: [String: [String: CachedSpeakerEmbedding]] = [:],
    includeAutoLabeled: Bool = true,
    batchSize: Int = 24,
    onProgress: (@Sendable (Double) -> Void)? = nil,
    onBatch: (@Sendable ([String: [String: CachedSpeakerEmbedding]]) async -> Void)? = nil
  ) async throws -> [String: [String: CachedSpeakerEmbedding]] {
    guard FileManager.default.fileExists(atPath: mergedAudioURL.path) else { return [:] }

    struct WorkItem: Sendable {
      let segment: DailySegment
      let missingSpeakerKeys: [String]
      let untaggedWholeClip: Bool
    }
    var work: [WorkItem] = []
    for seg in segments {
      guard !seg.fullText.isEmpty, seg.mergedDuration >= 0.85 else { continue }
      let cached = existingCache[seg.id] ?? [:]
      if seg.hasSpeakers {
        let missing = seg.orderedSpeakers.filter { spk in
          guard cached[spk] == nil else { return false }
          if SpeakerIdentity.customName(for: spk) == nil { return true }
          // Also extract clean v2 embeddings for auto-labeled speakers not locked by user confirmation
          // so calibration feedback can automatically correct previously mislabeled segments.
          return includeAutoLabeled && !seg.isSpeakerManuallyConfirmed(spk)
        }
        if !missing.isEmpty {
          work.append(WorkItem(segment: seg, missingSpeakerKeys: missing, untaggedWholeClip: false))
        }
      } else if cached.isEmpty && seg.mergedDuration <= 45.0 {
        work.append(WorkItem(segment: seg, missingSpeakerKeys: [], untaggedWholeClip: true))
      }
    }
    guard !work.isEmpty else { return [:] }

    try await ensureModelsLoaded(onProgress: onProgress)
    guard let embModel = embeddingModel else { return [:] }

    // Run outside actor isolation across 4 parallel workers (each with its own AVAudioFile handle)
    // so CoreML ANE executes at peak ~140 segments/sec throughput.
    nonisolated(unsafe) let sharedModel = embModel
    let workerCount = min(4, max(1, work.count))
    let chunkSize = max(workerCount, batchSize)
    var allResults: [String: [String: CachedSpeakerEmbedding]] = [:]
    allResults.reserveCapacity(work.count)

    var batchStart = 0
    while batchStart < work.count {
      let batchEnd = min(work.count, batchStart + chunkSize)
      let slice = Array(work[batchStart..<batchEnd])
      let activeWorkers = min(workerCount, slice.count)

      let batchMap: [String: [String: CachedSpeakerEmbedding]] = await withTaskGroup(
        of: [String: [String: CachedSpeakerEmbedding]].self
      ) { group in
        for wIdx in 0..<activeWorkers {
          let workerItems = stride(from: wIdx, to: slice.count, by: activeWorkers).map { slice[$0] }
          group.addTask {
            guard let file = try? AVAudioFile(forReading: mergedAudioURL) else { return [:] }
            let srcFormat = file.processingFormat
            guard srcFormat.sampleRate > 0,
              let targetFormat = AVAudioFormat(
                commonFormat: .pcmFormatFloat32, sampleRate: Self.sampleRate, channels: 1,
                interleaved: false)
            else { return [:] }
            let monoSrc = AVAudioFormat(
              commonFormat: .pcmFormatFloat32, sampleRate: srcFormat.sampleRate, channels: 1,
              interleaved: false)!
            let converter =
              srcFormat.sampleRate == Self.sampleRate
              ? nil : AVAudioConverter(from: monoSrc, to: targetFormat)

            var localOut: [String: [String: CachedSpeakerEmbedding]] = [:]
            for item in workerItems {
              let seg = item.segment
              guard
                let segSamples = try? Self.loadMono16kSlice(
                  from: file,
                  startSeconds: seg.mergedOffset,
                  durationSeconds: seg.mergedDuration,
                  converter: converter,
                  targetFormat: targetFormat),
                segSamples.count >= Self.minActiveSamplesForManualEnrollment
              else { continue }

              var segMap: [String: CachedSpeakerEmbedding] = [:]
              if item.untaggedWholeClip {
                if let vp = try? Self.extractVoiceprint(
                  fromSamples: segSamples,
                  timeRanges: nil,
                  embModel: sharedModel,
                  minActiveSamples: Self.minActiveSamplesForMatching)
                {
                  segMap["spk_1"] = CachedSpeakerEmbedding(
                    embedding: vp.embedding, activeSeconds: vp.activeSeconds)
                }
              } else {
                let lines = seg.transcript ?? []
                for spkKey in item.missingSpeakerKeys {
                  var ranges: [(start: Double, end: Double)] = []
                  for (i, line) in lines.enumerated() {
                    guard SpeakerIdentity.normalize(line.speaker) == spkKey else { continue }
                    let start = max(0, line.startOffset)
                    let end: Double = {
                      if line.endOffset > start + 0.05 { return line.endOffset }
                      if i + 1 < lines.count, lines[i + 1].startOffset > start + 0.05 {
                        return lines[i + 1].startOffset
                      }
                      return min(seg.mergedDuration, start + 2.5)
                    }()
                    ranges.append((start, end))
                  }
                  if let vp = try? Self.extractVoiceprint(
                    fromSamples: segSamples,
                    timeRanges: ranges.isEmpty ? nil : ranges,
                    embModel: sharedModel,
                    minActiveSamples: Self.minActiveSamplesForManualEnrollment)
                  {
                    segMap[spkKey] = CachedSpeakerEmbedding(
                      embedding: vp.embedding, activeSeconds: vp.activeSeconds)
                  }
                }
              }
              if !segMap.isEmpty {
                localOut[seg.id] = segMap
              }
            }
            return localOut
          }
        }
        var merged: [String: [String: CachedSpeakerEmbedding]] = [:]
        for await partial in group {
          for (segID, spkMap) in partial { merged[segID] = spkMap }
        }
        return merged
      }

      for (segID, spkMap) in batchMap {
        allResults[segID] = spkMap
      }
      if let onBatch, !batchMap.isEmpty {
        await onBatch(batchMap)
      }
      batchStart = batchEnd
    }

    return allResults
  }

  /// Extracts per-speaker WeSpeaker v2 embeddings for already-diarized (e.g. cloud Gemini/OpenAI)
  /// generic speakers AND matches them against saved `profiles` in one pass. Even when `profiles`
  /// is empty, passing `cacheEmbeddingsEvenIfNoProfiles: true` caches every speaker's 256-dim vector
  /// during recording so later naming/calibration is instant (< 10 ms) with zero audio re-processing.
  func identifyNamedSpeakers(
    in lines: [TranscriptLine],
    audioURL: URL,
    profiles: [VoiceprintProfile],
    cacheEmbeddingsEvenIfNoProfiles: Bool = false,
    onProgress: (@Sendable (Double) -> Void)? = nil
  ) async throws -> (lines: [TranscriptLine], speakerEmbeddings: [String: CachedSpeakerEmbedding]) {
    guard !lines.isEmpty else { return (lines, [:]) }
    guard !profiles.isEmpty || cacheEmbeddingsEvenIfNoProfiles else { return (lines, [:]) }

    var rangesBySpeaker: [String: [(start: Double, end: Double)]] = [:]
    for (idx, line) in lines.enumerated() {
      guard let spk = SpeakerIdentity.normalize(line.speaker),
        SpeakerIdentity.customName(for: spk) == nil
      else { continue }
      let start = max(0, line.startOffset)
      let end: Double = {
        if line.endOffset > start + 0.05 { return line.endOffset }
        if idx + 1 < lines.count, lines[idx + 1].startOffset > start + 0.05 {
          return lines[idx + 1].startOffset
        }
        return start + 2.0
      }()
      rangesBySpeaker[spk, default: []].append((start, end))
    }
    guard !rangesBySpeaker.isEmpty else { return (lines, [:]) }

    try await ensureModelsLoaded(onProgress: onProgress)
    guard let embModel = embeddingModel else { return (lines, [:]) }
    let allSamples = try Self.loadMono16kFloat(from: audioURL)

    var embeddings: [String: CachedSpeakerEmbedding] = [:]
    for (spk, ranges) in rangesBySpeaker {
      if let vp = try? Self.extractVoiceprint(
        fromSamples: allSamples,
        timeRanges: ranges,
        embModel: embModel,
        minActiveSamples: Self.minActiveSamplesForManualEnrollment)
      {
        embeddings[spk] = CachedSpeakerEmbedding(
          embedding: vp.embedding, activeSeconds: vp.activeSeconds)
      }
    }
    guard !embeddings.isEmpty else { return (lines, [:]) }
    guard !profiles.isEmpty else { return (lines, embeddings) }

    let vecs = embeddings.mapValues(\.embedding)
    let durs = embeddings.mapValues(\.activeSeconds)
    let matched = VoiceprintStore.matchClusterEmbeddings(
      vecs, profiles: profiles, activeSecondsBySpeaker: durs)
    guard !matched.isEmpty else { return (lines, embeddings) }

    let renamedLines = lines.map { line -> TranscriptLine in
      if let spk = SpeakerIdentity.normalize(line.speaker), let profile = matched[spk] {
        return TranscriptLine(
          startOffset: line.startOffset, endOffset: line.endOffset,
          wallClock: line.wallClock, text: line.text, speaker: profile.name)
      }
      return line
    }
    var remapped: [String: CachedSpeakerEmbedding] = [:]
    for (spk, cached) in embeddings {
      remapped[matched[spk]?.name ?? spk] = cached
    }
    return (renamedLines, remapped)
  }

  /// Aligns pre-computed `DiarizationOutput` (from parallel recording-time CoreML inference) onto
  /// ASR `TranscriptLine`s and resolves saved voiceprint names in < 1 ms.
  static func applyPrecomputedDiarization(
    _ output: DiarizationOutput,
    to lines: [TranscriptLine],
    profiles: [VoiceprintProfile]
  ) -> (lines: [TranscriptLine], speakerEmbeddings: [String: CachedSpeakerEmbedding]) {
    guard !lines.isEmpty, !output.spans.isEmpty else { return (lines, [:]) }
    let aligned = alignSpeakersWithMapping(lines: lines, spans: output.spans)
    var canonicalEmbeddings: [String: CachedSpeakerEmbedding] = [:]
    for (rawSpk, canonicalSpk) in aligned.speakerMap {
      if let emb = output.speakerEmbeddings[rawSpk] {
        let dur = output.speakerActiveSeconds[rawSpk]
          ?? output.spans.filter { $0.speaker == rawSpk }.reduce(0.0) { $0 + $1.duration }
        canonicalEmbeddings[canonicalSpk] = CachedSpeakerEmbedding(
          embedding: emb, activeSeconds: dur)
      }
    }
    guard !profiles.isEmpty, !canonicalEmbeddings.isEmpty else {
      return (aligned.lines, canonicalEmbeddings)
    }
    let vecs = canonicalEmbeddings.mapValues(\.embedding)
    let durs = canonicalEmbeddings.mapValues(\.activeSeconds)
    let matched = VoiceprintStore.matchClusterEmbeddings(
      vecs, profiles: profiles, activeSecondsBySpeaker: durs)
    guard !matched.isEmpty else {
      return (aligned.lines, canonicalEmbeddings)
    }
    let renamedLines = aligned.lines.map { line -> TranscriptLine in
      if let spk = line.speaker, let profile = matched[spk] {
        return TranscriptLine(
          startOffset: line.startOffset, endOffset: line.endOffset,
          wallClock: line.wallClock, text: line.text, speaker: profile.name)
      }
      return line
    }
    var remappedEmbeddings: [String: CachedSpeakerEmbedding] = [:]
    for (spk, cached) in canonicalEmbeddings {
      remappedEmbeddings[matched[spk]?.name ?? spk] = cached
    }
    return (renamedLines, remappedEmbeddings)
  }

  private struct WindowEmbeddingSample {
    let windowIndex: Int
    let localSpeaker: Int
    let embedding: [Float]
    let weight: Float
  }

  private struct WindowResult {
    let startSeconds: Double
    let validFrames: Int
    /// `activity[frame][localSpeaker]` in `{0, 1}`
    let activity: [[Float]]
  }

  private func runPipeline(
    samples: [Float],
    segModel: MLModel,
    embModel: MLModel,
    cosineThreshold: Float
  ) throws -> DiarizationOutput {
    let totalDuration = Double(samples.count) / Self.sampleRate
    guard samples.count >= 4_000 else {
      return DiarizationOutput(spans: [], speakerEmbeddings: [:])
    }  // < 0.25s

    // Build sliding 10-second windows with 5-second hop.
    var windowStarts: [Int] = [0]
    if samples.count > Self.windowSamples {
      var cursor = Self.hopSamples
      while cursor < samples.count {
        windowStarts.append(cursor)
        if cursor + Self.windowSamples >= samples.count { break }
        cursor += Self.hopSamples
      }
    }

    var windowResults: [WindowResult] = []
    var embeddingSamples: [WindowEmbeddingSample] = []

    for (winIdx, startSample) in windowStarts.enumerated() {
      let endSample = min(samples.count, startSample + Self.windowSamples)
      let validCount = endSample - startSample
      var padded = [Float](repeating: 0, count: Self.windowSamples)
      samples.withUnsafeBufferPointer { src in
        padded.withUnsafeMutableBufferPointer { dst in
          dst.baseAddress!.update(from: src.baseAddress!.advanced(by: startSample), count: validCount)
        }
      }

      let validFrames = min(
        Self.numFrames,
        max(1, Int(ceil(Double(validCount) / Self.sampleRate / Self.frameStepSeconds))))

      // 1. Pyannote segmentation -> [589][3] binary local speaker activity
      let activity = try runSegmentation(chunk: padded, model: segModel)
      windowResults.append(
        WindowResult(
          startSeconds: Double(startSample) / Self.sampleRate,
          validFrames: validFrames,
          activity: activity))

      // 2. Build clean (non-overlapping) masks for WeSpeaker embedding extraction
      var cleanMasks = Array(
        repeating: [Float](repeating: 0, count: Self.numFrames),
        count: Self.numLocalSpeakers)
      var cleanCounts = [Int](repeating: 0, count: Self.numLocalSpeakers)
      var rawCounts = [Int](repeating: 0, count: Self.numLocalSpeakers)

      for f in 0..<validFrames {
        let sum = activity[f][0] + activity[f][1] + activity[f][2]
        let isClean: Float = sum < 1.5 ? 1.0 : 0.0
        for s in 0..<Self.numLocalSpeakers {
          if activity[f][s] > 0.5 {
            rawCounts[s] += 1
            if isClean > 0.5 {
              cleanMasks[s][f] = 1.0
              cleanCounts[s] += 1
            }
          }
        }
      }

      // If all frames of an active speaker overlapped, fall back to its raw mask so it isn't lost.
      for s in 0..<Self.numLocalSpeakers {
        if cleanCounts[s] < Self.minActiveCleanFrames && rawCounts[s] >= Self.minActiveCleanFrames {
          for f in 0..<validFrames where activity[f][s] > 0.5 {
            cleanMasks[s][f] = 1.0
          }
          cleanCounts[s] = rawCounts[s]
        }
      }

      guard cleanCounts.contains(where: { $0 >= Self.minActiveCleanFrames }) else { continue }

      // 3. Extract each active local speaker's isolated clean PCM and embed via active-speech tiled
      // WeSpeaker v2 so neither zero-padding nor a second speaker's frames distort utterance CMVN.
      let stepSamples = Double(Self.windowSamples) / Double(Self.numFrames)
      for s in 0..<Self.numLocalSpeakers {
        guard cleanCounts[s] >= Self.minActiveCleanFrames else { continue }
        var speakerPCM: [Float] = []
        speakerPCM.reserveCapacity(Int(Double(cleanCounts[s]) * stepSamples) + 512)
        for f in 0..<validFrames where cleanMasks[s][f] > 0.5 {
          let lo = min(validCount, Int((Double(f) * stepSamples).rounded(.down)))
          let hi = min(validCount, Int((Double(f + 1) * stepSamples).rounded(.up)))
          if hi > lo {
            speakerPCM.append(contentsOf: samples[(startSample + lo)..<(startSample + hi)])
          }
        }
        guard speakerPCM.count >= 4_000 else { continue }
        if let vp = try? Self.extractVoiceprint(
          fromSamples: speakerPCM,
          timeRanges: nil,
          embModel: embModel,
          minActiveSamples: 4_000)
        {
          embeddingSamples.append(
            WindowEmbeddingSample(
              windowIndex: winIdx,
              localSpeaker: s,
              embedding: vp.embedding,
              weight: Float(max(cleanCounts[s], Int(vp.activeSeconds / Self.frameStepSeconds)))))
        }
      }
    }

    guard !embeddingSamples.isEmpty else {
      return DiarizationOutput(spans: [], speakerEmbeddings: [:])
    }

    // 4. Agglomerative average-linkage cosine clustering across all window-local speakers.
    let clusterAssignments = Self.clusterEmbeddings(
      embeddingSamples.map { ($0.embedding, $0.weight) },
      cosineDistanceThreshold: cosineThreshold)

    // Compute weighted L2-normalized centroid per global cluster for voiceprint matching/enrollment.
    var clusterSumVecs: [Int: [Float]] = [:]
    for (idx, sample) in embeddingSamples.enumerated() {
      let c = clusterAssignments[idx]
      let w = max(1, sample.weight)
      if var cur = clusterSumVecs[c] {
        for d in 0..<cur.count { cur[d] += sample.embedding[d] * w }
        clusterSumVecs[c] = cur
      } else {
        clusterSumVecs[c] = sample.embedding.map { $0 * w }
      }
    }
    var clusterCentroids: [Int: [Float]] = [:]
    for (c, sumVec) in clusterSumVecs {
      if let norm = Self.l2Normalize(sumVec) {
        clusterCentroids[c] = norm
      }
    }

    // Lookup: (windowIndex, localSpeaker) -> globalSpeakerIndex (0-based in chronological order)
    var localToCluster: [Int: [Int: Int]] = [:]
    for (idx, sample) in embeddingSamples.enumerated() {
      localToCluster[sample.windowIndex, default: [:]][sample.localSpeaker] = clusterAssignments[idx]
    }

    // 5. Stitch overlapping windows onto a uniform global frame grid (1 frame = 10/589 s)
    let totalGridFrames = max(1, Int(ceil(totalDuration / Self.frameStepSeconds)))
    let clusterCount = (clusterAssignments.max() ?? 0) + 1
    var votes = Array(
      repeating: [Float](repeating: 0, count: clusterCount),
      count: totalGridFrames)

    for (winIdx, win) in windowResults.enumerated() {
      guard let mapping = localToCluster[winIdx] else { continue }
      for f in 0..<win.validFrames {
        let t = win.startSeconds + Double(f) * Self.frameStepSeconds
        let g = Int((t / Self.frameStepSeconds).rounded())
        guard g >= 0 && g < totalGridFrames else { continue }
        // Triangular window weight favors center frames in overlap regions for smoother boundaries.
        let centerDist = abs(Double(f) - Double(Self.numFrames) * 0.5) / (Double(Self.numFrames) * 0.5)
        let w = Float(max(0.25, 1.0 - 0.65 * centerDist))
        for (localSpk, clusterID) in mapping where win.activity[f][localSpk] > 0.5 {
          votes[g][clusterID] += w
        }
      }
    }

    // Decode winning cluster per frame & renumber clusters strictly by first appearance (spk_1, spk_2...).
    var frameSpeaker = [Int?](repeating: nil, count: totalGridFrames)
    for g in 0..<totalGridFrames {
      var bestCluster: Int?
      var bestVote: Float = 0
      for c in 0..<clusterCount where votes[g][c] > bestVote {
        bestVote = votes[g][c]
        bestCluster = c
      }
      frameSpeaker[g] = bestCluster
    }

    // Smooth isolated tiny flickers (< 12 frames ≈ 0.2s) inside a continuous speaker turn.
    Self.smoothShortFlickers(&frameSpeaker, minRunFrames: 12)

    var firstSeenOrder: [Int: Int] = [:]
    var nextID = 1
    var spans: [DiarizedSpan] = []

    var runStart: Int?
    var runCluster: Int?
    func closeRun(at endFrame: Int) {
      guard let s = runStart, let c = runCluster else { return }
      let startSec = Double(s) * Self.frameStepSeconds
      let endSec = min(totalDuration, Double(endFrame) * Self.frameStepSeconds)
      if endSec - startSec >= 0.15 {
        let orderedNum: Int
        if let existing = firstSeenOrder[c] {
          orderedNum = existing
        } else {
          orderedNum = nextID
          firstSeenOrder[c] = nextID
          nextID += 1
        }
        let label = "spk_\(orderedNum)"
        if let last = spans.last, last.speaker == label, startSec - last.end <= 0.45 {
          spans[spans.count - 1] = DiarizedSpan(start: last.start, end: endSec, speaker: label)
        } else {
          spans.append(DiarizedSpan(start: startSec, end: endSec, speaker: label))
        }
      }
      runStart = nil
      runCluster = nil
    }

    for g in 0..<totalGridFrames {
      let cur = frameSpeaker[g]
      if cur != runCluster {
        closeRun(at: g)
        if let cur {
          runStart = g
          runCluster = cur
        }
      }
    }
    closeRun(at: totalGridFrames)
    var speakerEmbeddings: [String: [Float]] = [:]
    var speakerActiveSeconds: [String: Double] = [:]
    for (clusterID, orderedNum) in firstSeenOrder {
      let label = "spk_\(orderedNum)"
      if let centroid = clusterCentroids[clusterID] {
        speakerEmbeddings[label] = centroid
      }
      let activeFrames = frameSpeaker.reduce(0) { $0 + ($1 == clusterID ? 1 : 0) }
      speakerActiveSeconds[label] = Double(activeFrames) * Self.frameStepSeconds
    }
    return DiarizationOutput(
      spans: spans,
      speakerEmbeddings: speakerEmbeddings,
      speakerActiveSeconds: speakerActiveSeconds)
  }

  // MARK: - CoreML Inference Helpers

  private func runSegmentation(chunk: [Float], model: MLModel) throws -> [[Float]] {
    let audioArray = try MLMultiArray(
      shape: [1, 1, NSNumber(value: Self.windowSamples)], dataType: .float32)
    let dst = audioArray.dataPointer.assumingMemoryBound(to: Float.self)
    chunk.withUnsafeBufferPointer { src in
      dst.update(from: src.baseAddress!, count: Self.windowSamples)
    }

    let input = try MLDictionaryFeatureProvider(dictionary: [
      "audio": MLFeatureValue(multiArray: audioArray)
    ])
    let output = try model.prediction(from: input)
    guard let segArr = output.featureValue(for: "segments")?.multiArrayValue else {
      throw LocalDiarizerError.invalidModelOutput("Missing 'segments' tensor")
    }

    let frames = segArr.shape[1].intValue
    let classes = segArr.shape[2].intValue
    let strideF = segArr.strides[1].intValue
    let strideC = segArr.strides[2].intValue
    let ptr = segArr.dataPointer.assumingMemoryBound(to: Float.self)

    var activity = Array(
      repeating: [Float](repeating: 0, count: Self.numLocalSpeakers),
      count: frames)
    for f in 0..<frames {
      var bestIdx = 0
      var bestVal = -Float.greatestFiniteMagnitude
      let base = f * strideF
      for c in 0..<classes {
        let v = ptr[base + c * strideC]
        if v > bestVal {
          bestVal = v
          bestIdx = c
        }
      }
      if bestIdx < Self.powerset.count {
        for spk in Self.powerset[bestIdx] {
          activity[f][spk] = 1.0
        }
      }
    }
    return activity
  }

  private func runEmbedding(chunk: [Float], masks: [[Float]], model: MLModel) throws -> [[Float]] {
    try Self.runEmbeddingStatic(chunk: chunk, masks: masks, model: model)
  }

  private static func runEmbeddingStatic(
    chunk: [Float], masks: [[Float]], model: MLModel
  ) throws -> [[Float]] {
    let waveArr = try MLMultiArray(
      shape: [NSNumber(value: Self.numLocalSpeakers), NSNumber(value: Self.windowSamples)],
      dataType: .float32)
    let waveStride0 = waveArr.strides[0].intValue
    let wavePtr = waveArr.dataPointer.assumingMemoryBound(to: Float.self)
    chunk.withUnsafeBufferPointer { src in
      for s in 0..<Self.numLocalSpeakers {
        wavePtr.advanced(by: s * waveStride0).update(
          from: src.baseAddress!, count: Self.windowSamples)
      }
    }

    let maskArr = try MLMultiArray(
      shape: [NSNumber(value: Self.numLocalSpeakers), NSNumber(value: Self.numFrames)],
      dataType: .float32)
    let maskStride0 = maskArr.strides[0].intValue
    let maskPtr = maskArr.dataPointer.assumingMemoryBound(to: Float.self)
    for s in 0..<Self.numLocalSpeakers {
      masks[s].withUnsafeBufferPointer { src in
        maskPtr.advanced(by: s * maskStride0).update(from: src.baseAddress!, count: Self.numFrames)
      }
    }

    let input = try MLDictionaryFeatureProvider(dictionary: [
      "waveform": MLFeatureValue(multiArray: waveArr),
      "mask": MLFeatureValue(multiArray: maskArr),
    ])
    let output = try model.prediction(from: input)
    guard let embArr = output.featureValue(for: "embedding")?.multiArrayValue else {
      throw LocalDiarizerError.invalidModelOutput("Missing 'embedding' tensor")
    }

    let dim = embArr.shape[1].intValue
    let stride0 = embArr.strides[0].intValue
    let stride1 = embArr.strides[1].intValue
    let ptr = embArr.dataPointer.assumingMemoryBound(to: Float.self)

    var embeddings: [[Float]] = []
    embeddings.reserveCapacity(Self.numLocalSpeakers)
    for s in 0..<Self.numLocalSpeakers {
      var vec = [Float](repeating: 0, count: dim)
      let base = s * stride0
      for d in 0..<dim {
        vec[d] = ptr[base + d * stride1]
      }
      embeddings.append(vec)
    }
    return embeddings
  }

  // MARK: - Pure Math & Alignment (Unit-Testable)

  static func l2Normalize(_ v: [Float]) -> [Float]? {
    guard !v.isEmpty else { return nil }
    var sumSq: Float = 0
    for x in v {
      if !x.isFinite { return nil }
      sumSq += x * x
    }
    let norm = sqrt(sumSq)
    guard norm > 1e-6 else { return nil }
    var out = [Float](repeating: 0, count: v.count)
    var inv = 1.0 / norm
    vDSP_vsmul(v, 1, &inv, &out, 1, vDSP_Length(v.count))
    return out
  }

  static func cosineDistance(_ a: [Float], _ b: [Float]) -> Float {
    guard a.count == b.count, !a.isEmpty else { return 1.0 }
    var dot: Float = 0
    vDSP_dotpr(a, 1, b, 1, &dot, vDSP_Length(a.count))
    return max(0, min(2, 1.0 - dot))
  }

  /// Weighted agglomerative average-linkage clustering on L2-normalized speaker embeddings.
  static func clusterEmbeddings(
    _ items: [(embedding: [Float], weight: Float)],
    cosineDistanceThreshold: Float
  ) -> [Int] {
    guard !items.isEmpty else { return [] }
    if items.count == 1 { return [0] }

    struct Cluster {
      var memberIndices: [Int]
      var centroid: [Float]
      var totalWeight: Float
    }

    var clusters: [Cluster] = items.enumerated().map { idx, item in
      Cluster(memberIndices: [idx], centroid: item.embedding, totalWeight: max(1, item.weight))
    }

    while clusters.count > 1 {
      var bestI = 0
      var bestJ = 1
      var bestDist: Float = .greatestFiniteMagnitude
      for i in 0..<clusters.count {
        for j in (i + 1)..<clusters.count {
          let d = cosineDistance(clusters[i].centroid, clusters[j].centroid)
          if d < bestDist {
            bestDist = d
            bestI = i
            bestJ = j
          }
        }
      }
      guard bestDist <= cosineDistanceThreshold else { break }

      let a = clusters[bestI]
      let b = clusters[bestJ]
      let newWeight = a.totalWeight + b.totalWeight
      var mergedVec = [Float](repeating: 0, count: a.centroid.count)
      for d in 0..<mergedVec.count {
        mergedVec[d] = (a.centroid[d] * a.totalWeight + b.centroid[d] * b.totalWeight) / newWeight
      }
      let normVec = l2Normalize(mergedVec) ?? a.centroid
      clusters[bestI] = Cluster(
        memberIndices: a.memberIndices + b.memberIndices,
        centroid: normVec,
        totalWeight: newWeight)
      clusters.remove(at: bestJ)
    }

    var result = [Int](repeating: 0, count: items.count)
    for (clusterID, cluster) in clusters.enumerated() {
      for idx in cluster.memberIndices {
        result[idx] = clusterID
      }
    }
    return result
  }

  static func smoothShortFlickers(_ frames: inout [Int?], minRunFrames: Int) {
    guard frames.count > minRunFrames * 2 else { return }
    var i = 0
    while i < frames.count {
      var j = i + 1
      while j < frames.count && frames[j] == frames[i] { j += 1 }
      let len = j - i
      if len < minRunFrames, i > 0, j < frames.count,
        let left = frames[i - 1], let right = frames[j], left == right
      {
        for k in i..<j { frames[k] = left }
      }
      i = j
    }
  }

  /// Aligns diarized time spans onto existing timestamped ASR `TranscriptLine`s.
  /// If a single line spans multiple sentences across a speaker switch, splits cleanly at sentence
  /// boundaries before voting; also avoids breaking mid-sentence continuations across a turn edge.
  static func alignSpeakers(
    lines: [TranscriptLine], spans: [DiarizedSpan]
  ) -> [TranscriptLine] {
    alignSpeakersWithMapping(lines: lines, spans: spans).lines
  }

  static func alignSpeakersWithMapping(
    lines: [TranscriptLine], spans: [DiarizedSpan]
  ) -> (lines: [TranscriptLine], speakerMap: [String: String]) {
    guard !lines.isEmpty, !spans.isEmpty else { return (lines, [:]) }

    // Step 1: Expand any multi-sentence line that straddles >= 2 speakers into sentence-level lines.
    var expanded: [TranscriptLine] = []
    expanded.reserveCapacity(lines.count)
    for (idx, line) in lines.enumerated() {
      let start = line.startOffset
      let end: Double = {
        if line.endOffset > start + 0.05 { return line.endOffset }
        if idx + 1 < lines.count, lines[idx + 1].startOffset > start + 0.05 {
          return lines[idx + 1].startOffset
        }
        return max(start + 1.5, spans.last?.end ?? (start + 1.5))
      }()
      let sentences = SentenceSplitter.split(line.text)
      if sentences.count > 1 {
        let touchingSpeakers = Set(
          spans.filter { min(end, $0.end) > max(start, $0.start) }.map(\.speaker))
        if touchingSpeakers.count >= 2 {
          let totalChars = max(1, sentences.reduce(0) { $0 + max(1, $1.count) })
          let dur = max(0, end - start)
          var cursor = 0
          for s in sentences {
            let sStart = start + dur * (Double(cursor) / Double(totalChars))
            cursor += max(1, s.count)
            let sEnd = start + dur * (Double(cursor) / Double(totalChars))
            let delta = sStart - line.startOffset
            expanded.append(
              TranscriptLine(
                startOffset: sStart,
                endOffset: max(sStart, sEnd),
                wallClock: line.wallClock.addingTimeInterval(delta),
                text: s,
                speaker: line.speaker))
          }
          continue
        }
      }
      expanded.append(line)
    }

    // Dominant span across entire clip as fallback when a single ASR line lacks offsets.
    var totalBySpeaker: [String: Double] = [:]
    for span in spans {
      totalBySpeaker[span.speaker, default: 0] += span.duration
    }
    let dominantGlobal = totalBySpeaker.max(by: { $0.value < $1.value })?.key

    // Step 2: Vote each line against diarized spans by overlap seconds.
    struct ScoredLine {
      let line: TranscriptLine
      var speaker: String?
      let bestOverlap: Double
      let secondOverlap: Double
    }
    var scored: [ScoredLine] = expanded.enumerated().map { idx, line in
      let start = line.startOffset
      let end: Double = {
        if line.endOffset > start + 0.05 { return line.endOffset }
        if idx + 1 < expanded.count, expanded[idx + 1].startOffset > start + 0.05 {
          return expanded[idx + 1].startOffset
        }
        return max(start + 1.5, spans.last?.end ?? (start + 1.5))
      }()

      var overlapBySpeaker: [String: Double] = [:]
      for span in spans {
        let s = max(start, span.start)
        let e = min(end, span.end)
        if e > s {
          overlapBySpeaker[span.speaker, default: 0] += (e - s)
        }
      }

      let sorted = overlapBySpeaker.sorted { $0.value > $1.value }
      if let top = sorted.first {
        let second = sorted.count > 1 ? sorted[1].value : 0
        return ScoredLine(line: line, speaker: top.key, bestOverlap: top.value, secondOverlap: second)
      }

      let mid = (start + end) * 0.5
      let nearest = spans.min { a, b in
        let da = mid < a.start ? a.start - mid : (mid > a.end ? mid - a.end : 0)
        let db = mid < b.start ? b.start - mid : (mid > b.end ? mid - b.end : 0)
        return da < db
      }
      let chosen: String?
      if let n = nearest {
        let dist = mid < n.start ? n.start - mid : (mid > n.end ? mid - n.end : 0)
        chosen = dist <= 1.5 ? n.speaker : dominantGlobal
      } else {
        chosen = dominantGlobal
      }
      return ScoredLine(line: line, speaker: chosen, bestOverlap: 0, secondOverlap: 0)
    }

    // Step 3: Repair broken mid-sentence boundaries (e.g. ASR cut `"something that"` | `"was incredible."`
    // right near a diarization switch — keep the lowercase continuation fragment with the previous speaker).
    let terminals: Set<Character> = [".", "?", "!", "。", "？", "！", "”", "\""]
    for i in 1..<scored.count {
      guard let prevSpk = scored[i - 1].speaker, let curSpk = scored[i].speaker, prevSpk != curSpk
      else { continue }
      let prevText = scored[i - 1].line.text.trimmingCharacters(in: .whitespacesAndNewlines)
      let curText = scored[i].line.text.trimmingCharacters(in: .whitespacesAndNewlines)
      let prevEndedCleanly = prevText.last.map { terminals.contains($0) } ?? true
      let curStartsLowercase = curText.first.map { $0.isASCII && $0.isLowercase } ?? false
      let gap = scored[i].line.startOffset - scored[i - 1].line.endOffset
      let curDur = max(0, scored[i].line.endOffset - scored[i].line.startOffset)
      if !prevEndedCleanly && curStartsLowercase && gap < 0.8 && curDur <= 4.0 {
        scored[i].speaker = prevSpk
      }
    }

    // Step 4: Canonicalize speaker IDs strictly in order of first appearance (`spk_1`, `spk_2`, ...).
    var orderedLabels: [String: String] = [:]
    var nextNum = 1
    func canonical(_ raw: String) -> String {
      if let existing = orderedLabels[raw] { return existing }
      let label = "spk_\(nextNum)"
      orderedLabels[raw] = label
      nextNum += 1
      return label
    }

    let mapped = scored.map { item in
      TranscriptLine(
        startOffset: item.line.startOffset,
        endOffset: item.line.endOffset,
        wallClock: item.line.wallClock,
        text: item.line.text,
        speaker: item.speaker.map(canonical) ?? item.line.speaker)
    }
    return (mapped, orderedLabels)
  }

  /// Loads any WAV/M4A file as 16 kHz mono Float32 PCM samples.
  static func loadMono16kFloat(from url: URL) throws -> [Float] {
    let file = try AVAudioFile(forReading: url)
    let srcFormat = file.processingFormat
    guard srcFormat.sampleRate > 0 else {
      throw LocalDiarizerError.audioLoadFailed("Invalid sample rate")
    }
    guard
      let targetFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false)
    else {
      throw LocalDiarizerError.audioLoadFailed("Failed to create 16kHz format")
    }
    let monoSrc = AVAudioFormat(
      commonFormat: .pcmFormatFloat32, sampleRate: srcFormat.sampleRate, channels: 1,
      interleaved: false)!
    let converter =
      srcFormat.sampleRate == sampleRate ? nil : AVAudioConverter(from: monoSrc, to: targetFormat)

    let chunkFrames: AVAudioFrameCount = 32_768
    guard let readBuf = AVAudioPCMBuffer(pcmFormat: srcFormat, frameCapacity: chunkFrames) else {
      throw LocalDiarizerError.audioLoadFailed("Failed to allocate read buffer")
    }
    var out: [Float] = []
    out.reserveCapacity(Int(Double(file.length) * sampleRate / srcFormat.sampleRate) + 1024)
    while file.framePosition < file.length {
      try file.read(into: readBuf, frameCount: chunkFrames)
      if readBuf.frameLength == 0 { break }
      let mono = VoiceActivityDetector.smartMonoSamples(from: readBuf)
      if let converter {
        out.append(
          contentsOf: VoiceActivityDetector.resampleTo16k(
            mono, fromRate: srcFormat.sampleRate, converter: converter, targetFormat: targetFormat))
      } else {
        out.append(contentsOf: mono)
      }
    }
    return out
  }

  /// Seeks directly inside an already-open `AVAudioFile` and decodes only `[startSeconds, startSeconds + durationSeconds]`
  /// into 16 kHz mono Float32 PCM (zero temp files, bounded memory even on multi-hour daily audio).
  static func loadMono16kSlice(
    from file: AVAudioFile,
    startSeconds: Double,
    durationSeconds: Double,
    converter: AVAudioConverter?,
    targetFormat: AVAudioFormat
  ) throws -> [Float] {
    let srcFormat = file.processingFormat
    let srcRate = srcFormat.sampleRate
    guard srcRate > 0, durationSeconds > 0 else { return [] }
    let startFrame = max(0, min(file.length, AVAudioFramePosition((startSeconds * srcRate).rounded())))
    let wantedFrames = max(0, min(file.length - startFrame, AVAudioFramePosition((durationSeconds * srcRate).rounded())))
    guard wantedFrames > 0 else { return [] }

    file.framePosition = startFrame
    converter?.reset()

    let chunkFrames: AVAudioFrameCount = 16_384
    guard let readBuf = AVAudioPCMBuffer(pcmFormat: srcFormat, frameCapacity: chunkFrames) else {
      throw LocalDiarizerError.audioLoadFailed("Failed to allocate slice buffer")
    }
    var out: [Float] = []
    out.reserveCapacity(Int(Double(wantedFrames) * sampleRate / srcRate) + 512)
    var remaining = wantedFrames
    while remaining > 0 {
      let toRead = AVAudioFrameCount(min(AVAudioFramePosition(chunkFrames), remaining))
      try file.read(into: readBuf, frameCount: toRead)
      if readBuf.frameLength == 0 { break }
      remaining -= AVAudioFramePosition(readBuf.frameLength)
      let mono = VoiceActivityDetector.smartMonoSamples(from: readBuf)
      if let converter {
        out.append(
          contentsOf: VoiceActivityDetector.resampleTo16k(
            mono, fromRate: srcRate, converter: converter, targetFormat: targetFormat))
      } else {
        out.append(contentsOf: mono)
      }
    }
    return out
  }
}
