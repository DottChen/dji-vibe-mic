import AVFoundation
import Accelerate
import Foundation

nonisolated struct VoiceSpan: Equatable, Sendable {
  var start: Double
  var end: Double
  var duration: Double { max(0, end - start) }
}

nonisolated struct VoiceActivityConfig: Equatable, Sendable {
  var sampleRate: Double = 16_000
  var frameDuration: Double = 0.030
  /// Minimum speech-band RMS in dBFS so a quiet room never triggers on floor hiss,
  /// while still catching soft opening/closing syllables on lapel microphones.
  var minSpeechDB: Float = -50
  /// Required dB above the adaptive background noise floor.
  var snrMarginDB: Float = 6.5
  /// Minimum fraction of frame energy inside 120–5200 Hz (filters sub-100Hz rumble / ultrasonic hiss).
  var minSpeechBandRatio: Float = 0.25
  /// Rejects short non-speech bursts such as physical button clicks (< 240 ms).
  var minBurstDuration: Double = 0.24
  /// Generous pre-roll / post-roll margins so initial consonants, trailing syllables,
  /// and AAC priming never clip speech edges.
  var leadingPad: Double = 0.85
  var trailingPad: Double = 1.05
  /// Merges natural mid-sentence pauses so ASR keeps full linguistic context.
  var mergeGap: Double = 2.4
  /// Maximum duration of a single emitted span before splitting into a new chunk.
  var maxSpanDuration: Double = 480

  var frameSamples: Int { max(1, Int((sampleRate * frameDuration).rounded())) }
}

/// 2nd-order Butterworth bandpass filter (300–3400 Hz) built from cascaded high-pass + low-pass biquads.
nonisolated struct SpeechBandFilter: Sendable {
  private struct Biquad: Sendable {
    let b0, b1, b2, a1, a2: Float
    var z1: Float = 0
    var z2: Float = 0

    mutating func process(_ x: Float) -> Float {
      let y = b0 * x + z1
      z1 = b1 * x - a1 * y + z2
      z2 = b2 * x - a2 * y
      return y
    }

    static func highPass(cutoff: Double, sampleRate: Double, q: Double = 0.70710678) -> Biquad {
      let w0 = 2 * Double.pi * cutoff / sampleRate
      let cosW = cos(w0)
      let alpha = sin(w0) / (2 * q)
      let a0 = 1 + alpha
      return Biquad(
        b0: Float((1 + cosW) / 2 / a0),
        b1: Float(-(1 + cosW) / a0),
        b2: Float((1 + cosW) / 2 / a0),
        a1: Float(-2 * cosW / a0),
        a2: Float((1 - alpha) / a0)
      )
    }

    static func lowPass(cutoff: Double, sampleRate: Double, q: Double = 0.70710678) -> Biquad {
      let w0 = 2 * Double.pi * cutoff / sampleRate
      let cosW = cos(w0)
      let alpha = sin(w0) / (2 * q)
      let a0 = 1 + alpha
      return Biquad(
        b0: Float((1 - cosW) / 2 / a0),
        b1: Float((1 - cosW) / a0),
        b2: Float((1 - cosW) / 2 / a0),
        a1: Float(-2 * cosW / a0),
        a2: Float((1 - alpha) / a0)
      )
    }
  }

  private var hp: Biquad
  private var lp: Biquad

  init(sampleRate: Double) {
    let safeRate = max(8_000, sampleRate)
    // Broadened vocal passband (120–5200 Hz) preserves male fundamentals & initial sibilants
    // while still rejecting sub-100 Hz hum/handling thumps.
    hp = .highPass(cutoff: 120, sampleRate: safeRate)
    lp = .lowPass(cutoff: min(5_200, safeRate * 0.45), sampleRate: safeRate)
  }

  /// Returns (fullEnergy, speechBandEnergy) for one frame.
  mutating func frameEnergies(_ samples: UnsafeBufferPointer<Float>) -> (total: Float, speech: Float) {
    var total: Float = 0
    var speech: Float = 0
    for sample in samples {
      total += sample * sample
      let filtered = lp.process(hp.process(sample))
      speech += filtered * filtered
    }
    let count = Float(max(1, samples.count))
    return (total / count, speech / count)
  }
}

nonisolated struct VoiceFrameClassifier: Sendable {
  let config: VoiceActivityConfig
  private var filter: SpeechBandFilter
  private var noiseFloorDB: Float = -65
  private var initialized = false

  init(config: VoiceActivityConfig = VoiceActivityConfig()) {
    self.config = config
    self.filter = SpeechBandFilter(sampleRate: config.sampleRate)
  }

  struct FrameResult: Sendable {
    let isSpeech: Bool
    let level: Float
    let speechDB: Float
  }

  mutating func analyze(_ samples: UnsafeBufferPointer<Float>) -> FrameResult {
    let (totalMeanSq, speechMeanSq) = filter.frameEnergies(samples)
    let totalRMS = sqrt(max(totalMeanSq, 1e-12))
    let speechRMS = sqrt(max(speechMeanSq, 1e-12))
    let speechDB = 20 * log10(speechRMS)
    let bandRatio = totalMeanSq > 1e-10 ? speechMeanSq / totalMeanSq : 0

    if !initialized {
      noiseFloorDB = min(-48, max(-80, speechDB))
      initialized = true
    }

    let threshold = max(config.minSpeechDB, noiseFloorDB + config.snrMarginDB)
    let isSpeech = speechDB >= threshold && bandRatio >= config.minSpeechBandRatio

    // Adapt noise floor slowly downward always, and very gently upward only during non-speech.
    if speechDB < noiseFloorDB {
      noiseFloorDB = noiseFloorDB * 0.90 + speechDB * 0.10
    } else if !isSpeech {
      let capped = min(speechDB, -42)
      noiseFloorDB = noiseFloorDB * 0.985 + capped * 0.015
    }

    // Normalized meter 0...1 across -60 dBFS ... -6 dBFS.
    let totalDB = 20 * log10(totalRMS)
    let level = min(1, max(0, (totalDB + 60) / 54))
    return FrameResult(isSpeech: isSpeech, level: level, speechDB: speechDB)
  }
}

nonisolated enum VoiceActivityDetector {
  /// Detects speech spans in an in-memory mono float array.
  static func detectSpans(
    in samples: [Float], sampleRate: Double = 16_000, config: VoiceActivityConfig = VoiceActivityConfig()
  ) -> [VoiceSpan] {
    var cfg = config
    cfg.sampleRate = sampleRate
    let frameSize = cfg.frameSamples
    guard samples.count >= frameSize else { return [] }
    var classifier = VoiceFrameClassifier(config: cfg)
    var flags: [Bool] = []
    flags.reserveCapacity(samples.count / frameSize)
    samples.withUnsafeBufferPointer { ptr in
      var offset = 0
      while offset + frameSize <= ptr.count {
        let slice = UnsafeBufferPointer(rebasing: ptr[offset..<(offset + frameSize)])
        flags.append(classifier.analyze(slice).isSpeech)
        offset += frameSize
      }
    }
    let totalDuration = Double(samples.count) / sampleRate
    return spans(fromFrameFlags: flags, totalDuration: totalDuration, config: cfg)
  }

  /// Streams an audio file in constant memory and detects all human-speech spans.
  static func detectSpans(
    inFile url: URL, config: VoiceActivityConfig = VoiceActivityConfig()
  ) throws -> (spans: [VoiceSpan], totalDuration: Double) {
    let file = try AVAudioFile(forReading: url)
    let sourceFormat = file.processingFormat
    let totalDuration = Double(file.length) / sourceFormat.sampleRate
    guard totalDuration > 0.05 else { return ([], totalDuration) }

    var cfg = config
    cfg.sampleRate = 16_000
    guard
      let targetFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: cfg.sampleRate, channels: 1,
        interleaved: false)
    else { return ([], totalDuration) }

    let needsResample = sourceFormat.sampleRate != cfg.sampleRate
    let converter = needsResample
      ? AVAudioConverter(
        from: AVAudioFormat(
          commonFormat: .pcmFormatFloat32, sampleRate: sourceFormat.sampleRate, channels: 1,
          interleaved: false)!,
        to: targetFormat)
      : nil

    let readChunk: AVAudioFrameCount = 32_768
    guard let readBuffer = AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: readChunk)
    else { return ([], totalDuration) }

    var classifier = VoiceFrameClassifier(config: cfg)
    let frameSize = cfg.frameSamples
    var residual: [Float] = []
    residual.reserveCapacity(frameSize * 2)
    var flags: [Bool] = []

    while file.framePosition < file.length {
      try file.read(into: readBuffer, frameCount: readChunk)
      if readBuffer.frameLength == 0 { break }
      let mono = smartMonoSamples(from: readBuffer)
      let samples16k: [Float]
      if let converter {
        samples16k = resampleTo16k(
          mono, fromRate: sourceFormat.sampleRate, converter: converter, targetFormat: targetFormat)
      } else {
        samples16k = mono
      }
      residual.append(contentsOf: samples16k)
      var offset = 0
      residual.withUnsafeBufferPointer { ptr in
        while offset + frameSize <= ptr.count {
          let slice = UnsafeBufferPointer(rebasing: ptr[offset..<(offset + frameSize)])
          flags.append(classifier.analyze(slice).isSpeech)
          offset += frameSize
        }
      }
      if offset > 0 { residual.removeFirst(offset) }
    }

    return (spans(fromFrameFlags: flags, totalDuration: totalDuration, config: cfg), totalDuration)
  }

  /// Converts frame-level speech decisions into padded, denoised, merged spans.
  static func spans(
    fromFrameFlags flags: [Bool], totalDuration: Double, config: VoiceActivityConfig
  ) -> [VoiceSpan] {
    guard !flags.isEmpty, totalDuration > 0 else { return [] }
    let dt = config.frameDuration
    let minFrames = max(1, Int((config.minBurstDuration / dt).rounded(.up)))
    // Bridge unvoiced consonant gaps / brief syllable dips (up to 420 ms) without dropping edge words.
    let bridgeShortDropFrames = max(1, Int((0.42 / dt).rounded()))

    // Bridge tiny 1-6 frame dips inside a single syllable/word.
    var smoothed = flags
    var i = 0
    while i < smoothed.count {
      if smoothed[i] {
        var j = i + 1
        while j < smoothed.count && !smoothed[j] && (j - i - 1) <= bridgeShortDropFrames { j += 1 }
        if j < smoothed.count && smoothed[j] && j > i + 1 {
          for k in (i + 1)..<j { smoothed[k] = true }
        }
        i = j
      } else {
        i += 1
      }
    }

    // Collect contiguous runs that meet minimum burst duration.
    var rawSpans: [VoiceSpan] = []
    var startIndex: Int?
    for idx in 0...smoothed.count {
      let active = idx < smoothed.count ? smoothed[idx] : false
      if active && startIndex == nil {
        startIndex = idx
      } else if !active, let s = startIndex {
        if idx - s >= minFrames {
          let start = max(0, Double(s) * dt - config.leadingPad)
          let end = min(totalDuration, Double(idx) * dt + config.trailingPad)
          rawSpans.append(VoiceSpan(start: start, end: end))
        }
        startIndex = nil
      }
    }
    guard !rawSpans.isEmpty else { return [] }

    // Merge adjacent spans separated by less than mergeGap (unless exceeding maxSpanDuration).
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

    // Split any single very long continuous monologue cleanly so chunks stay bounded.
    var bounded: [VoiceSpan] = []
    for span in merged {
      var cursor = span.start
      while cursor < span.end {
        let stop = min(span.end, cursor + config.maxSpanDuration)
        bounded.append(VoiceSpan(start: cursor, end: stop))
        cursor = stop
      }
    }
    return bounded
  }

  /// Downmixes multi-channel PCM buffer to mono without -6 dB loss when one stereo side is silent.
  static func smartMonoSamples(from buffer: AVAudioPCMBuffer) -> [Float] {
    let frames = Int(buffer.frameLength)
    guard frames > 0, let channels = buffer.floatChannelData else { return [] }
    let channelCount = Int(buffer.format.channelCount)
    if channelCount == 1 {
      return Array(UnsafeBufferPointer(start: channels[0], count: frames))
    }
    // Check energy per channel so single-TX stereo (active left, silent right) stays full scale.
    var energies = [Float](repeating: 0, count: channelCount)
    for ch in 0..<channelCount {
      var sq: Float = 0
      vDSP_svesq(channels[ch], 1, &sq, vDSP_Length(frames))
      energies[ch] = sq
    }
    let peak = energies.max() ?? 0
    let activeChannels = (0..<channelCount).filter { energies[$0] > peak * 0.0025 }
    if activeChannels.isEmpty {
      return [Float](repeating: 0, count: frames)
    }
    if activeChannels.count == 1 {
      return Array(UnsafeBufferPointer(start: channels[activeChannels[0]], count: frames))
    }
    var out = [Float](repeating: 0, count: frames)
    let scale = 1.0 / Float(activeChannels.count)
    for ch in activeChannels {
      var factor = scale
      vDSP_vsma(channels[ch], 1, &factor, out, 1, &out, 1, vDSP_Length(frames))
    }
    return out
  }

  static func resampleTo16k(
    _ mono: [Float], fromRate: Double, converter: AVAudioConverter, targetFormat: AVAudioFormat
  ) -> [Float] {
    guard !mono.isEmpty else { return [] }
    guard
      let inFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: fromRate, channels: 1, interleaved: false),
      let inBuffer = AVAudioPCMBuffer(
        pcmFormat: inFormat, frameCapacity: AVAudioFrameCount(mono.count))
    else { return [] }
    inBuffer.frameLength = AVAudioFrameCount(mono.count)
    if let dst = inBuffer.floatChannelData?[0] {
      mono.withUnsafeBufferPointer { src in
        dst.update(from: src.baseAddress!, count: mono.count)
      }
    }
    let expected = AVAudioFrameCount(
      ceil(Double(mono.count) * targetFormat.sampleRate / fromRate) + 64)
    guard let outBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: expected) else {
      return []
    }
    var supplied = false
    var error: NSError?
    let status = converter.convert(to: outBuffer, error: &error) { _, outStatus in
      if supplied {
        outStatus.pointee = .noDataNow
        return nil
      }
      supplied = true
      outStatus.pointee = .haveData
      return inBuffer
    }
    guard status != .error, let outData = outBuffer.floatChannelData?[0] else { return [] }
    return Array(UnsafeBufferPointer(start: outData, count: Int(outBuffer.frameLength)))
  }
}

/// Real-time voice-gated chunker that buffers pre-roll audio and only writes to disk when speech occurs.
nonisolated final class StreamingVoiceGate {
  enum Output: Sendable {
    case opened(startDate: Date, samples: [Float])
    case append(samples: [Float])
    case closed(endDate: Date, voicedDuration: Double)
    case discarded
  }

  let config: VoiceActivityConfig
  private var classifier: VoiceFrameClassifier
  private let frameSize: Int
  private let preRollLimit: Int
  private let hangoverFrames: Int
  private let minSpeechFrames: Int
  private let softSplitFrames: Int
  private let hardSplitFrames: Int

  private var pendingSamples: [Float] = []
  private var preRoll: [Float] = []
  private var state: GateState = .idle
  private var onsetFrames = 0
  private var candidateDipFrames = 0
  private let maxCandidateDipFrames = 5  // Tolerate up to 150 ms unvoiced consonant dips at speech onset
  private var onsetBuffer: [Float] = []
  private var silentFrames = 0
  private var chunkFrames = 0
  private var voicedFrames = 0

  private enum GateState { case idle, candidate, active }

  private(set) var lastLevel: Float = 0
  var isVoiceActive: Bool { state == .active }

  init(
    config: VoiceActivityConfig = VoiceActivityConfig(),
    preRollSeconds: Double = 2.4,
    hangoverSeconds: Double = 2.5,
    softSplitSeconds: Double = 45,
    hardSplitSeconds: Double = 60
  ) {
    self.config = config
    self.classifier = VoiceFrameClassifier(config: config)
    self.frameSize = config.frameSamples
    self.preRollLimit = Int((config.sampleRate * preRollSeconds).rounded())
    self.hangoverFrames = max(1, Int((hangoverSeconds / config.frameDuration).rounded()))
    self.minSpeechFrames = max(2, Int((config.minBurstDuration / config.frameDuration).rounded()))
    self.softSplitFrames = max(10, Int((softSplitSeconds / config.frameDuration).rounded()))
    self.hardSplitFrames = max(softSplitFrames + 10, Int((hardSplitSeconds / config.frameDuration).rounded()))
  }

  func feed(
    _ samples: [Float],
    now: Date = Date(),
    neural: NeuralAudioSnapshot? = nil,
    profile: NeuralSpeechProfile = .liveMic
  ) -> [Output] {
    guard !samples.isEmpty else { return [] }
    pendingSamples.append(contentsOf: samples)
    var outputs: [Output] = []

    var offset = 0
    let total = pendingSamples.count
    while offset + frameSize <= total {
      let frame = Array(pendingSamples[offset..<(offset + frameSize)])
      let result = frame.withUnsafeBufferPointer { classifier.analyze($0) }
      lastLevel = result.level
      let frameEndTime = now.addingTimeInterval(
        -Double(total - (offset + frameSize)) / config.sampleRate)
      let isSpeech: Bool
      if let neural {
        isSpeech = neural.isHumanSpeech(
          energyDB: result.speechDB, currentlyActive: state == .active, profile: profile)
      } else {
        isSpeech = result.isSpeech
      }
      let requiredOnset = neural != nil ? min(4, minSpeechFrames) : minSpeechFrames
      step(
        frame: frame, speech: isSpeech, requiredOnsetFrames: requiredOnset,
        at: frameEndTime, outputs: &outputs)
      offset += frameSize
    }
    if offset > 0 { pendingSamples.removeFirst(offset) }
    return outputs
  }

  func flush(at now: Date = Date()) -> [Output] {
    var outputs: [Output] = []
    if state == .active {
      let voicedDuration = Double(voicedFrames) * config.frameDuration
      outputs.append(
        voicedFrames >= minSpeechFrames
          ? .closed(endDate: now, voicedDuration: voicedDuration) : .discarded)
    }
    resetChunkState()
    return outputs
  }

  private func step(
    frame: [Float], speech: Bool, requiredOnsetFrames: Int, at time: Date, outputs: inout [Output]
  ) {
    switch state {
    case .idle:
      if speech {
        state = .candidate
        onsetFrames = 1
        candidateDipFrames = 0
        onsetBuffer = frame
      } else {
        appendPreRoll(frame)
      }

    case .candidate:
      onsetBuffer.append(contentsOf: frame)
      if speech {
        onsetFrames += 1
        candidateDipFrames = 0
        if onsetFrames >= requiredOnsetFrames {
          var initial = preRoll
          initial.append(contentsOf: onsetBuffer)
          let start = time.addingTimeInterval(-Double(initial.count) / config.sampleRate)
          outputs.append(.opened(startDate: start, samples: initial))
          state = .active
          silentFrames = 0
          chunkFrames = initial.count / frameSize
          voicedFrames = onsetFrames
          onsetBuffer.removeAll(keepingCapacity: true)
          preRoll.removeAll(keepingCapacity: true)
        }
      } else {
        candidateDipFrames += 1
        if candidateDipFrames > maxCandidateDipFrames {
          // Short click/noise failed to sustain speech — fold back into pre-roll and stay idle.
          appendPreRoll(onsetBuffer)
          onsetBuffer.removeAll(keepingCapacity: true)
          onsetFrames = 0
          candidateDipFrames = 0
          state = .idle
        }
      }

    case .active:
      outputs.append(.append(samples: frame))
      chunkFrames += 1
      if speech {
        silentFrames = 0
        voicedFrames += 1
      } else {
        silentFrames += 1
      }

      let pauseBreak = chunkFrames >= softSplitFrames && silentFrames >= 12
      let ended = silentFrames >= hangoverFrames || pauseBreak || chunkFrames >= hardSplitFrames
      if ended {
        let voicedDuration = Double(voicedFrames) * config.frameDuration
        outputs.append(
          voicedFrames >= requiredOnsetFrames
            ? .closed(endDate: time, voicedDuration: voicedDuration) : .discarded)
        resetChunkState()
      }
    }
  }

  private func appendPreRoll(_ samples: [Float]) {
    preRoll.append(contentsOf: samples)
    if preRoll.count > preRollLimit {
      preRoll.removeFirst(preRoll.count - preRollLimit)
    }
  }

  private func resetChunkState() {
    state = .idle
    onsetFrames = 0
    candidateDipFrames = 0
    onsetBuffer.removeAll(keepingCapacity: true)
    silentFrames = 0
    chunkFrames = 0
    voicedFrames = 0
    preRoll.removeAll(keepingCapacity: true)
  }
}
