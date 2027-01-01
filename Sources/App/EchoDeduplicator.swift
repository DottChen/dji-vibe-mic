import Accelerate
import Foundation

/// Layer 1: Real-time acoustic envelope echo guard.
/// Compares rolling 30 ms RMS energy envelopes between computer playback (`SystemAudioCapture`)
/// and the user's lapel mic (`LiveMicCapture`) across 0–180 ms air-propagation lags.
/// Conservatively suppresses obvious loudspeaker bleed before triggering a live recording chunk,
/// while never suppressing loud close-talk speech from the user.
nonisolated final class AcousticEchoGuard: @unchecked Sendable {
  static let shared = AcousticEchoGuard()

  private let lock = NSLock()
  private let frameSamples = 480  // 30 ms @ 16 kHz
  private let historyLimit = 64   // ~1.92 s rolling envelope history

  private var systemActive = false
  private var activeSources: Set<String> = []
  private var sysResidual: [Float] = []
  private var micResidual: [Float] = []
  private var sysFrames: [(time: TimeInterval, rms: Float)] = []
  private var micFrames: [(time: TimeInterval, rms: Float)] = []

  func setSystemCaptureActive(_ active: Bool, source: String = "default") {
    lock.lock()
    if active {
      activeSources.insert(source)
      systemActive = true
    } else {
      activeSources.remove(source)
      if activeSources.isEmpty {
        systemActive = false
        sysResidual.removeAll(keepingCapacity: true)
        sysFrames.removeAll(keepingCapacity: true)
      }
    }
    lock.unlock()
  }

  func resetMic() {
    lock.lock()
    micResidual.removeAll(keepingCapacity: true)
    micFrames.removeAll(keepingCapacity: true)
    lock.unlock()
  }

  /// Feeds 16 kHz mono samples captured from CoreAudio Process Tap.
  func pushSystemSamples(_ samples16k: [Float], at now: Date = Date()) {
    guard !samples16k.isEmpty else { return }
    lock.lock()
    defer { lock.unlock() }
    systemActive = true
    sysResidual.append(contentsOf: samples16k)
    let endT = now.timeIntervalSinceReferenceDate
    var offset = 0
    let total = sysResidual.count
    while offset + frameSamples <= total {
      let rms = Self.frameRMS(sysResidual, offset: offset, count: frameSamples)
      let t = endT - Double(total - (offset + frameSamples)) / 16_000.0
      sysFrames.append((time: t, rms: rms))
      offset += frameSamples
    }
    if offset > 0 { sysResidual.removeFirst(offset) }
    if sysFrames.count > historyLimit {
      sysFrames.removeFirst(sysFrames.count - historyLimit)
    }
  }

  /// Feeds 16 kHz mono samples from the user's lapel mic and returns `true` when the latest
  /// envelope tightly tracks recent system playback at loudspeaker-bleed level.
  func shouldSuppressMicAsEcho(_ samples16k: [Float], at now: Date = Date()) -> Bool {
    guard !samples16k.isEmpty else { return false }
    lock.lock()
    defer { lock.unlock() }
    guard systemActive else { return false }

    micResidual.append(contentsOf: samples16k)
    let endT = now.timeIntervalSinceReferenceDate
    var offset = 0
    let total = micResidual.count
    while offset + frameSamples <= total {
      let rms = Self.frameRMS(micResidual, offset: offset, count: frameSamples)
      let t = endT - Double(total - (offset + frameSamples)) / 16_000.0
      micFrames.append((time: t, rms: rms))
      offset += frameSamples
    }
    if offset > 0 { micResidual.removeFirst(offset) }
    if micFrames.count > historyLimit {
      micFrames.removeFirst(micFrames.count - historyLimit)
    }

    return Self.evaluateLocked(sysFrames: sysFrames, micFrames: micFrames, now: endT)
  }

  /// Pure, unit-testable envelope correlation evaluator across 0–180 ms lags.
  static func evaluateEnvelopeEcho(
    sysFrames: [(time: TimeInterval, rms: Float)],
    micFrames: [(time: TimeInterval, rms: Float)],
    now: TimeInterval
  ) -> Bool {
    evaluateLocked(sysFrames: sysFrames, micFrames: micFrames, now: now)
  }

  private static func evaluateLocked(
    sysFrames: [(time: TimeInterval, rms: Float)],
    micFrames: [(time: TimeInterval, rms: Float)],
    now: TimeInterval
  ) -> Bool {
    let windowLen = 14  // ~420 ms envelope window
    guard sysFrames.count >= windowLen + 2, micFrames.count >= windowLen else { return false }
    guard let latestSys = sysFrames.last else { return false }
    // System playback must be genuinely active right now (within 300 ms).
    guard now - latestSys.time <= 0.30 else { return false }

    let recentMic = micFrames.suffix(windowLen)
    let micPeak = recentMic.map(\.rms).max() ?? 0
    let micPeakDB = 20 * log10(max(micPeak, 1e-7))
    // Never suppress loud close-talk speech on a lapel mic (> -16 dBFS).
    guard micPeakDB < -16.0, micPeak > 1e-4 else { return false }

    // Compare mic envelope against system envelope shifted by 0..180 ms (6 lags × 30 ms).
    let micVec = recentMic.map(\.rms)
    let micMean = micVec.reduce(0, +) / Float(windowLen)
    let micCentered = micVec.map { $0 - micMean }
    var micVar: Float = 0
    vDSP_svesq(micCentered, 1, &micVar, vDSP_Length(windowLen))
    guard micVar > 1e-10 else { return false }

    var bestNCC: Float = -1
    var bestSysMean: Float = 0

    for lag in 0...6 {
      let endIdx = sysFrames.count - lag
      let startIdx = endIdx - windowLen
      guard startIdx >= 0 else { continue }
      let sysSlice = sysFrames[startIdx..<endIdx]
      let sysVec = sysSlice.map(\.rms)
      let sysPeak = sysVec.max() ?? 0
      let sysPeakDB = 20 * log10(max(sysPeak, 1e-7))
      guard sysPeakDB >= -42.0 else { continue }

      let sysMean = sysVec.reduce(0, +) / Float(windowLen)
      let sysCentered = sysVec.map { $0 - sysMean }
      var sysVar: Float = 0
      vDSP_svesq(sysCentered, 1, &sysVar, vDSP_Length(windowLen))
      guard sysVar > 1e-10 else { continue }

      var cov: Float = 0
      vDSP_dotpr(micCentered, 1, sysCentered, 1, &cov, vDSP_Length(windowLen))
      let ncc = cov / sqrt(micVar * sysVar)
      if ncc > bestNCC {
        bestNCC = ncc
        bestSysMean = sysMean
      }
    }

    // Require high syllable-envelope correlation AND mic clearly quieter than digital system playback.
    return bestNCC >= 0.72 && micMean <= bestSysMean * 0.55
  }

  private static func frameRMS(_ samples: [Float], offset: Int, count: Int) -> Float {
    var sumSq: Float = 0
    samples.withUnsafeBufferPointer { ptr in
      vDSP_svesq(ptr.baseAddress!.advanced(by: offset), 1, &sumSq, vDSP_Length(count))
    }
    return sqrt(sumSq / Float(max(1, count)))
  }
}

/// Layer 2: Bidirectional post-transcription time + text line-level loudspeaker echo deduplicator.
/// Compares `.live` (microphone) lines against overlapping `.systemAudio` (computer playback) lines
/// so speaker bleed is cleanly pruned while any real user interjection in the same segment is kept.
nonisolated enum TranscriptEchoDeduplicator {
  struct LinePruneResult: Equatable, Sendable {
    let keptLines: [TranscriptLine]
    let droppedLineCount: Int

    var allDropped: Bool { keptLines.isEmpty && droppedLineCount > 0 }
  }

  /// Filters an incoming `.live` segment's lines against existing `.systemAudio` segments.
  static func pruneEchoedLines(
    from liveLines: [TranscriptLine],
    liveStart: Date,
    liveEnd: Date,
    systemSegments: [DailySegment],
    timePaddingSeconds: Double = 5.0
  ) -> LinePruneResult {
    guard !liveLines.isEmpty else { return LinePruneResult(keptLines: [], droppedLineCount: 0) }
    let relevantSys = systemSegments.filter { seg in
      seg.source == .systemAudio
        && seg.endDate.timeIntervalSince1970 >= liveStart.timeIntervalSince1970 - timePaddingSeconds
        && seg.startDate.timeIntervalSince1970 <= liveEnd.timeIntervalSince1970 + timePaddingSeconds
        && !seg.fullText.isEmpty
    }
    guard !relevantSys.isEmpty else {
      return LinePruneResult(keptLines: liveLines, droppedLineCount: 0)
    }

    var kept: [TranscriptLine] = []
    var dropped = 0

    for (idx, line) in liveLines.enumerated() {
      let lineStart = line.wallClock.timeIntervalSince1970
      let lineDur: Double = {
        if line.endOffset > line.startOffset + 0.05 { return line.endOffset - line.startOffset }
        if idx + 1 < liveLines.count {
          let nextStart = liveLines[idx + 1].wallClock.timeIntervalSince1970
          if nextStart > lineStart + 0.05 { return nextStart - lineStart }
        }
        return 3.0
      }()
      let lineEnd = lineStart + lineDur

      // Gather system audio text overlapping this specific mic line (±timePaddingSeconds)
      var sysPool: [String] = []
      for seg in relevantSys {
        for sLine in seg.transcript ?? [] {
          let sStart = sLine.wallClock.timeIntervalSince1970
          let sEnd = sStart + max(1.5, sLine.endOffset - sLine.startOffset)
          if sEnd >= lineStart - timePaddingSeconds && sStart <= lineEnd + timePaddingSeconds {
            sysPool.append(sLine.text)
          }
        }
        if sysPool.isEmpty
          && seg.endDate.timeIntervalSince1970 >= lineStart - timePaddingSeconds
          && seg.startDate.timeIntervalSince1970 <= lineEnd + timePaddingSeconds
        {
          sysPool.append(seg.fullText)
        }
      }

      if !sysPool.isEmpty, isTextEcho(micText: line.text, systemText: sysPool.joined(separator: " ")) {
        dropped += 1
      } else {
        kept.append(line)
      }
    }

    return LinePruneResult(keptLines: kept, droppedLineCount: dropped)
  }

  /// Retroactively prunes loudspeaker-bleed lines from existing `.live` segments after a new
  /// `.systemAudio` segment finishes transcribing (handles out-of-order transcription completion).
  /// Returns the number of fully-dropped or partially-pruned `.live` segments.
  static func retroactivelyPruneManifest(
    _ manifest: inout DailyManifest,
    forNewSystemSegments newSystemSegments: [DailySegment],
    timePaddingSeconds: Double = 5.0
  ) -> Int {
    let sysSegs = newSystemSegments.filter { $0.source == .systemAudio && !$0.fullText.isEmpty }
    guard !sysSegs.isEmpty else { return 0 }

    var removedSegmentCount = 0
    var updated: [DailySegment] = []
    updated.reserveCapacity(manifest.segments.count)

    for var seg in manifest.segments {
      guard seg.source == .live, let lines = seg.transcript, !lines.isEmpty else {
        updated.append(seg)
        continue
      }
      let result = pruneEchoedLines(
        from: lines,
        liveStart: seg.startDate,
        liveEnd: seg.endDate,
        systemSegments: sysSegs,
        timePaddingSeconds: timePaddingSeconds)
      if result.allDropped {
        removedSegmentCount += 1
      } else if result.droppedLineCount > 0 {
        seg.transcript = result.keptLines
        updated.append(seg)
        removedSegmentCount += 1
      } else {
        updated.append(seg)
      }
    }

    if removedSegmentCount > 0 {
      manifest.segments = updated
      manifest.skippedEchoCount += removedSegmentCount
    }
    return removedSegmentCount
  }

  /// Bilingual (Chinese + English) containment similarity: returns `true` when `micText` is
  /// substantially contained inside `systemText` (accounting for minor ASR wording differences).
  static func isTextEcho(micText: String, systemText: String) -> Bool {
    let micNorm = normalizeText(micText)
    let sysNorm = normalizeText(systemText)
    guard micNorm.count >= 2, !sysNorm.isEmpty else { return false }

    // Direct substring match catches clean loudspeaker echoes immediately.
    if sysNorm.contains(micNorm) { return true }

    // Split into bilingual tokens: each CJK char is a token, each ASCII word is a token.
    let micTokens = tokenize(micText)
    let sysTokens = tokenize(systemText)
    guard !micTokens.isEmpty, !sysTokens.isEmpty else { return false }

    // Token multiset containment (how many mic tokens appear in the overlapping system window).
    var sysCounts: [String: Int] = [:]
    for t in sysTokens { sysCounts[t, default: 0] += 1 }
    var matchedTokens = 0
    for t in micTokens {
      if let avail = sysCounts[t], avail > 0 {
        matchedTokens += 1
        sysCounts[t] = avail - 1
      }
    }
    let tokenCoverage = Double(matchedTokens) / Double(micTokens.count)

    // Character 2-gram containment handles Chinese homophones and English compound splits.
    let micGrams = charBigrams(micNorm)
    let sysGrams = Set(charBigrams(sysNorm))
    let bigramCoverage: Double = {
      guard !micGrams.isEmpty else { return tokenCoverage }
      let hits = micGrams.filter { sysGrams.contains($0) }.count
      return Double(hits) / Double(micGrams.count)
    }()

    // Short 1–3 token utterances require stricter match so real backchannels ("好的", "yeah")
    // are only pruned when strongly matched.
    if micTokens.count <= 3 {
      return tokenCoverage >= 0.90 || (tokenCoverage >= 0.66 && bigramCoverage >= 0.72)
    }
    return tokenCoverage >= 0.68 || bigramCoverage >= 0.62
      || (tokenCoverage >= 0.56 && bigramCoverage >= 0.52)
  }

  private static func normalizeText(_ raw: String) -> String {
    SentenceSplitter.normalizeForMatch(raw)
  }

  private static func tokenize(_ raw: String) -> [String] {
    var tokens: [String] = []
    var currentASCII = ""
    for scalar in raw.lowercased().unicodeScalars {
      if (0x4E00...0x9FFF).contains(scalar.value) {
        if !currentASCII.isEmpty {
          tokens.append(currentASCII)
          currentASCII = ""
        }
        tokens.append(String(scalar))
      } else if CharacterSet.alphanumerics.contains(scalar) {
        currentASCII.unicodeScalars.append(scalar)
      } else if !currentASCII.isEmpty {
        tokens.append(currentASCII)
        currentASCII = ""
      }
    }
    if !currentASCII.isEmpty { tokens.append(currentASCII) }
    return tokens
  }

  private static func charBigrams(_ norm: String) -> [String] {
    let chars = Array(norm)
    guard chars.count >= 2 else { return [] }
    return (0..<(chars.count - 1)).map { String(chars[$0...($0 + 1)]) }
  }
}
