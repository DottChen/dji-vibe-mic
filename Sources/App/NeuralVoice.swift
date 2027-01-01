import AVFoundation
import Foundation
import SoundAnalysis

/// Operating profile for neural speech vs. music/singing gating.
nonisolated enum NeuralSpeechProfile: Sendable {
  /// Close-talk microphone: allows human voice talking over moderate room music,
  /// while rejecting pure song vocals / singing / rap bleeding from loudspeakers.
  case liveMic
  /// System playback audio (browser / meetings / videos): strictly rejects singing,
  /// rap, and music-dominated tracks so songs in Chrome/YouTube/Bilibili never transcribe.
  case systemAudio
}

/// Snapshot from Apple's on-device SoundAnalysis neural classifier (runs on ANE/CPU, zero extra bundle size).
nonisolated struct NeuralAudioSnapshot: Equatable, Sendable {
  let speechConfidence: Double
  let musicConfidence: Double
  let singingConfidence: Double
  let observed: Bool

  init(
    speechConfidence: Double,
    musicConfidence: Double,
    singingConfidence: Double = 0,
    observed: Bool
  ) {
    self.speechConfidence = speechConfidence
    self.musicConfidence = musicConfidence
    self.singingConfidence = singingConfidence
    self.observed = observed
  }

  static let unobserved = NeuralAudioSnapshot(
    speechConfidence: 0, musicConfidence: 0, singingConfidence: 0, observed: false)

  /// Hysteretic speech decision that rejects pure background music and singing-dominated vocals,
  /// while reliably capturing real human speech (including tonal Chinese speech over loud speakers).
  func isHumanSpeech(
    energyDB: Float,
    currentlyActive: Bool,
    profile: NeuralSpeechProfile = .liveMic
  ) -> Bool {
    guard observed, energyDB >= -52 else { return false }

    switch profile {
    case .liveMic:
      // On a close-talk mic, real speech over speaker music can simultaneously trigger moderate
      // `music` (~0.75-0.88) and mild `singing` (~0.25-0.42). Only veto when pure singing
      // clearly dominates over speech.
      if singingConfidence >= 0.55 && singingConfidence > speechConfidence {
        return false
      }
      let strongMusic = musicConfidence >= 0.50
      if currentlyActive {
        return speechConfidence >= (strongMusic ? 0.24 : 0.15)
      } else {
        return speechConfidence >= (strongMusic ? 0.34 : 0.22)
      }

    case .systemAudio:
      // System playback mixes song vocals & instruments at equal gain (music apps like QQ Music,
      // Spotify, Apple Music are already excluded at CoreAudio level; this guards browser songs/MVs).
      if singingConfidence >= 0.50 && singingConfidence >= speechConfidence * 0.90 {
        return false
      }
      if musicConfidence >= 0.55 {
        if currentlyActive {
          return speechConfidence >= 0.30 && speechConfidence >= musicConfidence * 0.38
        } else {
          return speechConfidence >= 0.46 && speechConfidence >= musicConfidence * 0.52
        }
      }
      return speechConfidence >= (currentlyActive ? 0.16 : 0.24)
    }
  }
}

/// Shared speech/singing/music label extractors for Apple `SNClassifySoundRequest(.version1)`.
nonisolated enum NeuralSpeechTaxonomy {
  static let speechIdentifiers: [String] = [
    "speech", "whispering",
  ]
  // Note: exclude "humming" (triggers ~0.34 on clean tonal Mandarin speech) and "rapping"
  // (triggers ~0.42 when a human speaks normally over rhythmic speaker music).
  static let singingIdentifiers: [String] = [
    "singing", "choir_singing",
  ]
  static let musicIdentifiers: [String] = [
    "music", "singing", "choir_singing",
  ]

  static func extract(from result: SNClassificationResult) -> NeuralAudioSnapshot {
    let speech = speechIdentifiers
      .compactMap { result.classification(forIdentifier: $0)?.confidence }
      .max() ?? 0
    let singing = singingIdentifiers
      .compactMap { result.classification(forIdentifier: $0)?.confidence }
      .max() ?? 0
    let music = musicIdentifiers
      .compactMap { result.classification(forIdentifier: $0)?.confidence }
      .max() ?? 0
    return NeuralAudioSnapshot(
      speechConfidence: speech, musicConfidence: music, singingConfidence: singing, observed: true)
  }
}

/// Streaming neural speech tracker fed by `LiveMicCapture` / `SystemAudioCapture` on their serial audio queue.
nonisolated final class LiveNeuralSpeechTracker: NSObject, SNResultsObserving, @unchecked Sendable {
  private let lock = NSLock()
  private var snapshot = NeuralAudioSnapshot.unobserved
  private var analyzer: SNAudioStreamAnalyzer?
  private var samplePosition: AVAudioFramePosition = 0
  private let format: AVAudioFormat

  init(format: AVAudioFormat) {
    self.format = format
    super.init()
    start()
  }

  var current: NeuralAudioSnapshot {
    lock.lock()
    defer { lock.unlock() }
    return snapshot
  }

  func start() {
    stop()
    do {
      let request = try SNClassifySoundRequest(classifierIdentifier: .version1)
      request.windowDuration = CMTime(seconds: 0.75, preferredTimescale: 1_000)
      request.overlapFactor = 0.65
      let stream = SNAudioStreamAnalyzer(format: format)
      try stream.add(request, withObserver: self)
      analyzer = stream
      samplePosition = 0
      lock.lock()
      snapshot = .unobserved
      lock.unlock()
    } catch {
      analyzer = nil
    }
  }

  func analyze(_ samples: [Float]) {
    guard let analyzer, !samples.isEmpty else { return }
    let count = AVAudioFrameCount(samples.count)
    guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count) else { return }
    buffer.frameLength = count
    if let dst = buffer.floatChannelData?[0] {
      samples.withUnsafeBufferPointer { src in
        dst.update(from: src.baseAddress!, count: samples.count)
      }
    }
    analyzer.analyze(buffer, atAudioFramePosition: samplePosition)
    samplePosition += AVAudioFramePosition(count)
  }

  func stop() {
    analyzer?.completeAnalysis()
    analyzer?.removeAllRequests()
    analyzer = nil
    samplePosition = 0
    lock.lock()
    snapshot = .unobserved
    lock.unlock()
  }

  func request(_ request: SNRequest, didProduce result: SNResult) {
    guard let classification = result as? SNClassificationResult else { return }
    let next = NeuralSpeechTaxonomy.extract(from: classification)
    lock.lock()
    snapshot = next
    lock.unlock()
  }

  func request(_ request: SNRequest, didFailWithError error: Error) {
    lock.lock()
    snapshot = .unobserved
    lock.unlock()
  }
}

/// Offline neural speech span detector for recorded WAV/M4A files (runs on ANE in ~0.1s per clip).
nonisolated enum NeuralFileVoiceDetector {
  private final class WindowCollector: NSObject, SNResultsObserving, @unchecked Sendable {
    var windows: [(start: Double, end: Double, snapshot: NeuralAudioSnapshot)] = []
    var error: Error?

    func request(_ request: SNRequest, didProduce result: SNResult) {
      guard let r = result as? SNClassificationResult else { return }
      let start = r.timeRange.start.seconds
      let dur = r.timeRange.duration.seconds
      guard start.isFinite, dur.isFinite, dur > 0 else { return }
      windows.append((start: max(0, start), end: max(0, start + dur), snapshot: NeuralSpeechTaxonomy.extract(from: r)))
    }

    func request(_ request: SNRequest, didFailWithError error: Error) {
      self.error = error
    }
  }

  /// Clip-level safety net for system audio: vetoes browser songs/MVs where singing dominates
  /// and only 1-2 brief windows flickered as speech. Never vetoes `.liveMic` clips because a short
  /// spoken sentence surrounded by 2.4s pre-roll + 2.5s hangover of speaker music legitimately has
  /// >60% music frames around real human speech.
  static func isClipDominatedByMusicOrSinging(
    windows: [NeuralAudioSnapshot],
    speechWindowCount: Int,
    profile: NeuralSpeechProfile
  ) -> Bool {
    guard !windows.isEmpty else { return false }
    guard speechWindowCount > 0 else { return true }
    guard profile == .systemAudio else { return false }

    let total = Double(windows.count)
    let strongSingingCount = windows.filter {
      $0.singingConfidence >= 0.45 && $0.singingConfidence >= $0.speechConfidence * 0.85
    }.count
    let musicCount = windows.filter { $0.musicConfidence >= 0.65 }.count
    let peakSpeech = windows.map(\.speechConfidence).max() ?? 0
    let meanSpeech = windows.map(\.speechConfidence).reduce(0, +) / total
    let meanMusic = windows.map(\.musicConfidence).reduce(0, +) / total

    // Veto only when singing clearly dominates and there is no sustained clean speech.
    if strongSingingCount >= max(2, speechWindowCount) && peakSpeech < 0.78 {
      return true
    }
    if Double(musicCount) / total >= 0.75 && Double(strongSingingCount) / total >= 0.30
      && meanMusic > meanSpeech * 1.4
    {
      return true
    }
    return false
  }

  /// Detects human-speech spans in an audio file using Apple SoundAnalysis, rejecting pure music,
  /// singing/rap lyrics, typing, and room noise while preserving generous leading/trailing margins.
  static func detectSpeechSpans(
    inFile url: URL,
    profile: NeuralSpeechProfile = .liveMic,
    config: VoiceActivityConfig = VoiceActivityConfig()
  ) throws -> (spans: [VoiceSpan], totalDuration: Double) {
    let file = try AVAudioFile(forReading: url)
    let totalDuration = Double(file.length) / max(1, file.processingFormat.sampleRate)
    guard totalDuration >= 0.35 else { return ([], totalDuration) }

    let request = try SNClassifySoundRequest(classifierIdentifier: .version1)
    request.windowDuration = CMTime(seconds: 0.75, preferredTimescale: 1_000)
    request.overlapFactor = 0.65

    let collector = WindowCollector()
    let analyzer = try SNAudioFileAnalyzer(url: url)
    try analyzer.add(request, withObserver: collector)
    analyzer.analyze()

    if let err = collector.error { throw err }
    guard !collector.windows.isEmpty else { return ([], totalDuration) }

    // Neural windows already span 0.75s around speech edges, so cap extra padding cleanly
    // (~0.50s lead + ~0.70s tail on top of window edges = ~0.9-1.1s effective margin).
    let leadPad = min(config.leadingPad, 0.50)
    let trailPad = min(config.trailingPad, 0.70)

    let ordered = collector.windows.sorted(by: { $0.start < $1.start })
    var active = false
    var rawSpans: [VoiceSpan] = []
    var speechWindowCount = 0
    for item in ordered {
      let speech = item.snapshot.isHumanSpeech(
        energyDB: -20, currentlyActive: active, profile: profile)
      active = speech
      if speech {
        speechWindowCount += 1
        let s = max(0, item.start - leadPad)
        let e = min(totalDuration, item.end + trailPad)
        rawSpans.append(VoiceSpan(start: s, end: e))
      }
    }
    guard !rawSpans.isEmpty else { return ([], totalDuration) }

    if isClipDominatedByMusicOrSinging(
      windows: ordered.map(\.snapshot), speechWindowCount: speechWindowCount, profile: profile)
    {
      return ([], totalDuration)
    }

    // Merge overlapping / closely adjacent speech spans (preserving mid-sentence pauses).
    var merged: [VoiceSpan] = [rawSpans[0]]
    for next in rawSpans.dropFirst() {
      let last = merged[merged.count - 1]
      if next.start - last.end <= config.mergeGap,
        next.end - last.start <= config.maxSpanDuration
      {
        merged[merged.count - 1] = VoiceSpan(start: last.start, end: max(last.end, next.end))
      } else {
        merged.append(next)
      }
    }

    var bounded: [VoiceSpan] = []
    for span in merged {
      var cursor = span.start
      while cursor < span.end {
        let stop = min(span.end, cursor + config.maxSpanDuration)
        bounded.append(VoiceSpan(start: cursor, end: stop))
        cursor = stop
      }
    }
    return (bounded, totalDuration)
  }
}
