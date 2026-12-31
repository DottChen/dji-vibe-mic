import AVFoundation
import Foundation
import SoundAnalysis

/// Snapshot from Apple's on-device SoundAnalysis neural classifier (runs on ANE/CPU, zero extra bundle size).
nonisolated struct NeuralAudioSnapshot: Equatable, Sendable {
  let speechConfidence: Double
  let musicConfidence: Double
  let observed: Bool

  static let unobserved = NeuralAudioSnapshot(
    speechConfidence: 0, musicConfidence: 0, observed: false)

  /// Hysteretic speech decision that rejects background music, singing, keyboard typing, and fans,
  /// while immediately activating when a human talks — even over background music.
  func isHumanSpeech(energyDB: Float, currentlyActive: Bool) -> Bool {
    guard observed, energyDB >= -52 else { return false }
    let strongMusic = musicConfidence >= 0.50
    if currentlyActive {
      let holdThreshold = strongMusic ? 0.24 : 0.15
      return speechConfidence >= holdThreshold
    } else {
      let enterThreshold = strongMusic ? 0.34 : 0.22
      return speechConfidence >= enterThreshold
    }
  }
}

/// Shared speech/music label extractors for Apple `SNClassifySoundRequest(.version1)`.
nonisolated enum NeuralSpeechTaxonomy {
  static let speechIdentifiers: [String] = [
    "speech", "conversation", "narration_monologue", "whispering",
  ]
  static let musicIdentifiers: [String] = [
    "music", "singing", "musical_instrument",
  ]

  static func extract(from result: SNClassificationResult) -> NeuralAudioSnapshot {
    let speech = speechIdentifiers
      .compactMap { result.classification(forIdentifier: $0)?.confidence }
      .max() ?? 0
    let music = musicIdentifiers
      .compactMap { result.classification(forIdentifier: $0)?.confidence }
      .max() ?? 0
    return NeuralAudioSnapshot(speechConfidence: speech, musicConfidence: music, observed: true)
  }
}

/// Streaming neural speech tracker fed by `LiveMicCapture` on its serial audio queue.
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

  /// Detects human-speech spans in an audio file using Apple SoundAnalysis, rejecting pure music,
  /// typing, and room noise while preserving generous leading/trailing margins around real speech.
  static func detectSpeechSpans(
    inFile url: URL,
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

    var active = false
    var rawSpans: [VoiceSpan] = []
    for item in collector.windows.sorted(by: { $0.start < $1.start }) {
      let speech = item.snapshot.isHumanSpeech(energyDB: -20, currentlyActive: active)
      active = speech
      if speech {
        let s = max(0, item.start - leadPad)
        let e = min(totalDuration, item.end + trailPad)
        rawSpans.append(VoiceSpan(start: s, end: e))
      }
    }
    guard !rawSpans.isEmpty else { return ([], totalDuration) }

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
