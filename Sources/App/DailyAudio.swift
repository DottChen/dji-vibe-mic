import AVFoundation
import CoreAudio
import Foundation

nonisolated struct CompletedLiveChunk: Sendable {
  let url: URL
  let startDate: Date
  let endDate: Date
  let rawDuration: Double
  let voicedDuration: Double
}

/// Captures directly from DJI Wireless Mic Rx without changing the system default mic,
/// writing only voice-gated chunks to disk so long silent periods cost zero storage.
nonisolated final class LiveMicCapture: @unchecked Sendable {
  private let queue = DispatchQueue(label: "mic3.daily.capture", qos: .utility)
  private var engine: AVAudioEngine?
  private var configObserver: NSObjectProtocol?
  private var gate = StreamingVoiceGate()
  private var neuralTracker: LiveNeuralSpeechTracker?
  private var converter: AVAudioConverter?
  private var activeFile: AVAudioFile?
  private var activeURL: URL?
  private var activeStart: Date?
  private var running = false
  private var workDir: URL?
  private var lastRawMark: Date?
  private var lastMeterUpdate = Date.distantPast

  private var onChunkReady: (@Sendable (CompletedLiveChunk) -> Void)?
  private var onMeter: (@Sendable (Float, Bool) -> Void)?
  private var onRawElapsed: (@Sendable (Double, Date) -> Void)?
  private var onError: (@Sendable (String) -> Void)?

  private static let format16k = AVAudioFormat(
    commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!

  func start(
    deviceID: AudioObjectID,
    workDirectory: URL,
    onChunkReady: @escaping @Sendable (CompletedLiveChunk) -> Void,
    onMeter: @escaping @Sendable (Float, Bool) -> Void,
    onRawElapsed: @escaping @Sendable (Double, Date) -> Void,
    onError: @escaping @Sendable (String) -> Void
  ) {
    queue.async { [self] in
      stopLocked()
      self.workDir = workDirectory
      self.onChunkReady = onChunkReady
      self.onMeter = onMeter
      self.onRawElapsed = onRawElapsed
      self.onError = onError
      self.gate = StreamingVoiceGate()
      self.neuralTracker = LiveNeuralSpeechTracker(format: Self.format16k)
      do {
        try FileManager.default.createDirectory(
          at: workDirectory, withIntermediateDirectories: true)
        try startEngineLocked(deviceID: deviceID)
        running = true
        lastRawMark = Date()
      } catch {
        onError(error.localizedDescription)
        stopLocked()
      }
    }
  }

  func stop(completion: (@Sendable () -> Void)? = nil) {
    queue.async { [self] in
      stopLocked()
      completion?()
    }
  }

  private func startEngineLocked(deviceID: AudioObjectID) throws {
    let engine = AVAudioEngine()
    let input = engine.inputNode
    guard let audioUnit = input.audioUnit else {
      throw NSError(
        domain: "VibeMic.Capture", code: 1,
        userInfo: [NSLocalizedDescriptionKey: "Microphone audio unit unavailable"])
    }
    var targetDevice = deviceID
    let status = AudioUnitSetProperty(
      audioUnit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
      &targetDevice, UInt32(MemoryLayout<AudioObjectID>.size))
    guard status == noErr else {
      throw NSError(
        domain: "VibeMic.Capture", code: Int(status),
        userInfo: [NSLocalizedDescriptionKey: "Could not bind capture to Wireless Mic Rx (\(status))"])
    }

    let hwFormat = input.outputFormat(forBus: 0)
    guard hwFormat.sampleRate > 0, hwFormat.channelCount > 0 else {
      throw NSError(
        domain: "VibeMic.Capture", code: 2,
        userInfo: [NSLocalizedDescriptionKey: "Invalid hardware format on Wireless Mic Rx"])
    }

    let monoHw = AVAudioFormat(
      commonFormat: .pcmFormatFloat32, sampleRate: hwFormat.sampleRate, channels: 1,
      interleaved: false)!
    converter = hwFormat.sampleRate == 16_000 ? nil : AVAudioConverter(from: monoHw, to: Self.format16k)

    input.installTap(onBus: 0, bufferSize: 4096, format: hwFormat) { [weak self] buffer, _ in
      guard let self else { return }
      let mono = VoiceActivityDetector.smartMonoSamples(from: buffer)
      let rate = buffer.format.sampleRate
      let capturedAt = Date()
      let capturedUptime = ProcessInfo.processInfo.systemUptime
      self.queue.async {
        self.processSamplesLocked(mono, sampleRate: rate, at: capturedAt, uptime: capturedUptime)
      }
    }

    engine.prepare()
    try engine.start()
    self.engine = engine

    configObserver = NotificationCenter.default.addObserver(
      forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
    ) { [weak self] _ in
      self?.queue.async { [weak self] in
        guard let self, self.running else { return }
        self.flushGateLocked(at: Date())
      }
    }
  }

  private func processSamplesLocked(
    _ mono: [Float], sampleRate: Double, at now: Date, uptime: Double
  ) {
    guard running, !mono.isEmpty else { return }
    let samples16k: [Float]
    if let converter {
      samples16k = VoiceActivityDetector.resampleTo16k(
        mono, fromRate: sampleRate, converter: converter, targetFormat: Self.format16k)
    } else {
      samples16k = mono
    }

    // Periodically account raw connected recording time (handles midnight rollover too).
    if let mark = lastRawMark, now.timeIntervalSince(mark) >= 5 {
      onRawElapsed?(now.timeIntervalSince(mark), mark)
      lastRawMark = now
    }

    // Real-time PBFDAF Acoustic Echo Cancellation: subtracts loudspeaker playback (including
    // QQ Music / Spotify / Apple Music) from the lapel mic while preserving close-talk user voice.
    let aec = AcousticEchoCanceller.shared.processMicSamples(samples16k, endUptime: uptime)
    let cleanSamples = aec.cleanedSamples
    guard !cleanSamples.isEmpty else { return }

    // Feed Apple SoundAnalysis neural speech classifier with the echo-cancelled audio.
    neuralTracker?.analyze(cleanSamples)
    var neuralSnapshot = neuralTracker?.current

    // Suppress pure residual loudspeaker bleed while idle so songs never open a recording chunk.
    let echoSuppressed =
      aec.suppressedAsPureEcho
      || AcousticEchoGuard.shared.shouldSuppressMicAsEcho(cleanSamples, at: now)
    if echoSuppressed && !gate.isVoiceActive {
      neuralSnapshot = NeuralAudioSnapshot(
        speechConfidence: 0, musicConfidence: 0, singingConfidence: 0, observed: true)
    }

    let events = gate.feed(cleanSamples, now: now, neural: neuralSnapshot, profile: .liveMic)
    for event in events { handleGateEventLocked(event) }

    if now.timeIntervalSince(lastMeterUpdate) >= 0.12 {
      lastMeterUpdate = now
      onMeter?(gate.lastLevel, gate.isVoiceActive)
    }
  }

  private func handleGateEventLocked(_ event: StreamingVoiceGate.Output) {
    switch event {
    case .opened(let startDate, let samples):
      closeActiveFileLocked(delete: true)
      guard let workDir else { return }
      let dayKey = DailyStorage.dayKey(for: startDate)
      let dir = workDir.appendingPathComponent(dayKey, isDirectory: true)
      try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      let stamp = Int64(startDate.timeIntervalSince1970 * 1000)
      let url = dir.appendingPathComponent("live-\(stamp).wav")
      do {
        let file = try AVAudioFile(
          forWriting: url, settings: Self.format16k.settings,
          commonFormat: .pcmFormatFloat32, interleaved: false)
        activeFile = file
        activeURL = url
        activeStart = startDate
        writeSamplesLocked(samples, to: file)
      } catch {
        onError?(error.localizedDescription)
      }

    case .append(let samples):
      if let file = activeFile {
        writeSamplesLocked(samples, to: file)
      }

    case .closed(let endDate, let voicedDuration):
      let url = activeURL
      let start = activeStart
      closeActiveFileLocked(delete: false)
      if let url, let start {
        let raw = max(voicedDuration, endDate.timeIntervalSince(start))
        onChunkReady?(
          CompletedLiveChunk(
            url: url, startDate: start, endDate: endDate,
            rawDuration: raw, voicedDuration: voicedDuration))
      }

    case .discarded:
      closeActiveFileLocked(delete: true)
    }
  }

  private func writeSamplesLocked(_ samples: [Float], to file: AVAudioFile) {
    guard !samples.isEmpty,
      let buffer = AVAudioPCMBuffer(
        pcmFormat: Self.format16k, frameCapacity: AVAudioFrameCount(samples.count))
    else { return }
    buffer.frameLength = AVAudioFrameCount(samples.count)
    if let dst = buffer.floatChannelData?[0] {
      samples.withUnsafeBufferPointer { src in
        dst.update(from: src.baseAddress!, count: samples.count)
      }
    }
    try? file.write(from: buffer)
  }

  private func flushGateLocked(at now: Date) {
    for event in gate.flush(at: now) { handleGateEventLocked(event) }
  }

  private func closeActiveFileLocked(delete: Bool) {
    let url = activeURL
    activeFile = nil
    activeURL = nil
    activeStart = nil
    if delete, let url {
      try? FileManager.default.removeItem(at: url)
    }
  }

  private func stopLocked() {
    let now = Date()
    if let mark = lastRawMark, running {
      let delta = now.timeIntervalSince(mark)
      if delta > 0.2 { onRawElapsed?(delta, mark) }
    }
    lastRawMark = nil
    running = false
    if let observer = configObserver {
      NotificationCenter.default.removeObserver(observer)
      configObserver = nil
    }
    if let engine {
      engine.inputNode.removeTap(onBus: 0)
      engine.stop()
      self.engine = nil
    }
    converter = nil
    neuralTracker?.stop()
    neuralTracker = nil
    AcousticEchoGuard.shared.resetMic()
    AcousticEchoCanceller.shared.resetMic()
    flushGateLocked(at: now)
    onMeter?(0, false)
  }
}

nonisolated struct TrimmedVoiceClip: Sendable {
  let clipURL: URL
  let startDate: Date
  let endDate: Date
  let rawDuration: Double
  let voicedDuration: Double
}

/// Strips silent / non-speech regions from any WAV/M4A recording and writes compact speech-only AAC clips.
nonisolated enum VoiceTrimmer {
  private static let outputSampleRate: Double = 16_000

  static func trimToSpeechClips(
    inputURL: URL,
    fileStartDate: Date,
    outputDirectory: URL,
    prefix: String,
    profile: NeuralSpeechProfile = .liveMic,
    config: VoiceActivityConfig = VoiceActivityConfig()
  ) throws -> (clips: [TrimmedVoiceClip], totalRawDuration: Double) {
    // Prefer macOS native SoundAnalysis neural human-speech detection so background music,
    // singing/rap lyrics, typing, and fans are cleanly rejected; fall back to DSP energy VAD
    // only if SoundAnalysis fails.
    let (spans, totalDuration): ([VoiceSpan], Double)
    if let neuralResult = try? NeuralFileVoiceDetector.detectSpeechSpans(
      inFile: inputURL, profile: profile, config: config)
    {
      (spans, totalDuration) = neuralResult
    } else {
      (spans, totalDuration) = try VoiceActivityDetector.detectSpans(
        inFile: inputURL, config: config)
    }
    guard !spans.isEmpty else { return ([], totalDuration) }
    try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

    let reader = try AVAudioFile(forReading: inputURL)
    let srcFormat = reader.processingFormat
    let srcRate = srcFormat.sampleRate
    guard
      let targetPCM = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: outputSampleRate, channels: 1,
        interleaved: false)
    else { return ([], totalDuration) }

    let aacSettings: [String: Any] = [
      AVFormatIDKey: kAudioFormatMPEG4AAC,
      AVSampleRateKey: outputSampleRate,
      AVNumberOfChannelsKey: 1,
      AVEncoderBitRateKey: 48_000,
    ]

    var clips: [TrimmedVoiceClip] = []
    let monoSrcFormat = AVAudioFormat(
      commonFormat: .pcmFormatFloat32, sampleRate: srcRate, channels: 1, interleaved: false)!

    func writeSilence(_ seconds: Double, to writer: AVAudioFile) throws -> AVAudioFrameCount {
      let frames = AVAudioFrameCount((seconds * outputSampleRate).rounded())
      guard frames > 0,
        let buf = AVAudioPCMBuffer(pcmFormat: targetPCM, frameCapacity: frames)
      else { return 0 }
      buf.frameLength = frames
      if let dst = buf.floatChannelData?[0] {
        dst.initialize(repeating: 0, count: Int(frames))
      }
      try writer.write(from: buf)
      return frames
    }

    for (index, span) in spans.enumerated() {
      let startFrame = max(0, AVAudioFramePosition((span.start * srcRate).rounded(.down)))
      let endFrame = min(reader.length, AVAudioFramePosition((span.end * srcRate).rounded(.up)))
      guard endFrame > startFrame else { continue }

      let clipURL = outputDirectory.appendingPathComponent(
        "\(prefix)-\(Int64(fileStartDate.timeIntervalSince1970))-\(index).m4a")
      try? FileManager.default.removeItem(at: clipURL)

      let writer = try AVAudioFile(
        forWriting: clipURL, settings: aacSettings,
        commonFormat: .pcmFormatFloat32, interleaved: false)
      let converter = srcRate == outputSampleRate
        ? nil : AVAudioConverter(from: monoSrcFormat, to: targetPCM)

      reader.framePosition = startFrame
      var remaining = endFrame - startFrame
      let chunkCapacity: AVAudioFrameCount = 32_768
      guard let readBuf = AVAudioPCMBuffer(pcmFormat: srcFormat, frameCapacity: chunkCapacity) else {
        continue
      }

      var writtenFrames: AVAudioFrameCount = 0
      // If speech starts right at file boundary (0s), add 250ms silence cushion so AAC priming
      // and ASR decoders never clip the initial syllable.
      if span.start < 0.25 {
        writtenFrames += try writeSilence(0.25, to: writer)
      }
      while remaining > 0 {
        let toRead = AVAudioFrameCount(min(AVAudioFramePosition(chunkCapacity), remaining))
        try reader.read(into: readBuf, frameCount: toRead)
        if readBuf.frameLength == 0 { break }
        remaining -= AVAudioFramePosition(readBuf.frameLength)

        let mono = VoiceActivityDetector.smartMonoSamples(from: readBuf)
        let samples16k = converter.map {
          VoiceActivityDetector.resampleTo16k(
            mono, fromRate: srcRate, converter: $0, targetFormat: targetPCM)
        } ?? mono
        guard !samples16k.isEmpty,
          let outBuf = AVAudioPCMBuffer(
            pcmFormat: targetPCM, frameCapacity: AVAudioFrameCount(samples16k.count))
        else { continue }
        outBuf.frameLength = AVAudioFrameCount(samples16k.count)
        if let dst = outBuf.floatChannelData?[0] {
          samples16k.withUnsafeBufferPointer { src in
            dst.update(from: src.baseAddress!, count: samples16k.count)
          }
        }
        try writer.write(from: outBuf)
        writtenFrames += outBuf.frameLength
      }
      if totalDuration - span.end < 0.25 {
        writtenFrames += try writeSilence(0.25, to: writer)
      }

      let voicedDuration = Double(writtenFrames) / outputSampleRate
      guard voicedDuration >= 0.35 else {
        try? FileManager.default.removeItem(at: clipURL)
        continue
      }
      let spanStart = fileStartDate.addingTimeInterval(span.start)
      let spanEnd = fileStartDate.addingTimeInterval(span.end)
      clips.append(
        TrimmedVoiceClip(
          clipURL: clipURL,
          startDate: spanStart,
          endDate: spanEnd,
          rawDuration: span.duration,
          voicedDuration: voicedDuration))
    }

    return (clips, totalDuration)
  }
}

/// Chronologically merges existing day audio + new trimmed voice clips into a single daily M4A file.
nonisolated enum DailyAudioMerger {
  struct PendingClip: Sendable {
    let segment: DailySegment
    let clipURL: URL
  }

  /// Rebuilds `mergedURL` with all segments in exact chronological order, returning updated offsets.
  static func merge(
    existingMergedURL: URL,
    existingSegments: [DailySegment],
    newClips: [PendingClip]
  ) async throws -> [DailySegment] {
    guard !newClips.isEmpty else { return existingSegments }

    let hasExisting = FileManager.default.fileExists(atPath: existingMergedURL.path)
    let existingAsset = hasExisting ? AVURLAsset(url: existingMergedURL) : nil
    let existingTrack: AVAssetTrack? =
      if let existingAsset {
        try await existingAsset.loadTracks(withMediaType: .audio).first
      } else { nil }
    let existingDurationSec: Double =
      if let existingAsset {
        try await existingAsset.load(.duration).seconds
      } else { 0 }

    enum Item {
      case existing(DailySegment)
      case incoming(DailySegment, URL)
      var startDate: Date {
        switch self {
        case .existing(let s): s.startDate
        case .incoming(let s, _): s.startDate
        }
      }
    }

    var ordered: [Item] = existingSegments.map(Item.existing)
    ordered.append(contentsOf: newClips.map { Item.incoming($0.segment, $0.clipURL) })
    ordered.sort { $0.startDate < $1.startDate }

    let composition = AVMutableComposition()
    guard
      let compTrack = composition.addMutableTrack(
        withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
    else {
      throw NSError(
        domain: "VibeMic.Merge", code: 1,
        userInfo: [NSLocalizedDescriptionKey: "Failed to create audio composition track"])
    }

    var cursor = CMTime.zero
    var updatedSegments: [DailySegment] = []

    for item in ordered {
      switch item {
      case .existing(var seg):
        guard let existingTrack, existingDurationSec > 0 else { continue }
        let safeStart = max(0, min(seg.mergedOffset, existingDurationSec))
        let safeEnd = max(safeStart, min(seg.mergedOffset + seg.mergedDuration, existingDurationSec))
        let dur = safeEnd - safeStart
        guard dur > 0.05 else { continue }
        let range = CMTimeRange(
          start: CMTime(seconds: safeStart, preferredTimescale: 48_000),
          duration: CMTime(seconds: dur, preferredTimescale: 48_000))
        try compTrack.insertTimeRange(range, of: existingTrack, at: cursor)
        seg.mergedOffset = cursor.seconds
        seg.mergedDuration = dur
        cursor = CMTimeAdd(cursor, range.duration)
        updatedSegments.append(seg)

      case .incoming(var seg, let clipURL):
        let clipAsset = AVURLAsset(url: clipURL)
        guard let clipTrack = try await clipAsset.loadTracks(withMediaType: .audio).first else {
          continue
        }
        let clipDuration = try await clipAsset.load(.duration)
        guard clipDuration.seconds > 0.05 else { continue }
        let range = CMTimeRange(start: .zero, duration: clipDuration)
        try compTrack.insertTimeRange(range, of: clipTrack, at: cursor)
        seg.mergedOffset = cursor.seconds
        seg.mergedDuration = clipDuration.seconds
        cursor = CMTimeAdd(cursor, clipDuration)
        updatedSegments.append(seg)
      }
    }

    let tmpURL = existingMergedURL.deletingLastPathComponent()
      .appendingPathComponent(".\(UUID().uuidString)-merged.m4a")
    try? FileManager.default.removeItem(at: tmpURL)

    guard
      let exporter = AVAssetExportSession(
        asset: composition, presetName: AVAssetExportPresetAppleM4A)
    else {
      throw NSError(
        domain: "VibeMic.Merge", code: 2,
        userInfo: [NSLocalizedDescriptionKey: "Failed to create M4A export session"])
    }
    try await exporter.export(to: tmpURL, as: .m4a)

    try FileManager.default.createDirectory(
      at: existingMergedURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    if FileManager.default.fileExists(atPath: existingMergedURL.path) {
      _ = try FileManager.default.replaceItemAt(existingMergedURL, withItemAt: tmpURL)
    } else {
      try FileManager.default.moveItem(at: tmpURL, to: existingMergedURL)
    }
    return updatedSegments
  }

  /// Extracts a single segment slice from the day's merged M4A (used for re-transcribing any segment).
  static func extractSegment(
    from mergedURL: URL, offset: Double, duration: Double, to outputURL: URL
  ) async throws {
    let asset = AVURLAsset(url: mergedURL)
    guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
      throw NSError(
        domain: "VibeMic.Extract", code: 1,
        userInfo: [NSLocalizedDescriptionKey: "Merged audio has no audio track"])
    }
    let total = try await asset.load(.duration).seconds
    let start = max(0, min(offset, total))
    let dur = max(0.05, min(duration, total - start))
    let composition = AVMutableComposition()
    guard
      let compTrack = composition.addMutableTrack(
        withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
    else {
      throw NSError(
        domain: "VibeMic.Extract", code: 2,
        userInfo: [NSLocalizedDescriptionKey: "Could not allocate composition track"])
    }
    let range = CMTimeRange(
      start: CMTime(seconds: start, preferredTimescale: 48_000),
      duration: CMTime(seconds: dur, preferredTimescale: 48_000))
    try compTrack.insertTimeRange(range, of: track, at: .zero)
    try? FileManager.default.removeItem(at: outputURL)
    guard
      let exporter = AVAssetExportSession(
        asset: composition, presetName: AVAssetExportPresetAppleM4A)
    else {
      throw NSError(
        domain: "VibeMic.Extract", code: 3,
        userInfo: [NSLocalizedDescriptionKey: "Could not create export session"])
    }
    try await exporter.export(to: outputURL, as: .m4a)
  }
}
