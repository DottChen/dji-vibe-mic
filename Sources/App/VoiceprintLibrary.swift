import AVFoundation
import CoreAudio
import Foundation

/// A persistent named speaker voiceprint backed by a 256-dim L2-normalized WeSpeaker ResNet34-LM
/// embedding so the speaker is automatically recognized and labeled across future recordings.
nonisolated struct VoiceprintProfile: Codable, Equatable, Sendable, Identifiable {
  let id: String
  var name: String
  var embedding: [Float]
  var sampleCount: Int
  var colorIndex: Int
  var updatedAt: Date
}

/// Thread-safe persistent store of named speaker voiceprint embeddings and cosine matching engine.
nonisolated final class VoiceprintStore: @unchecked Sendable {
  static let shared = VoiceprintStore()

  /// Cosine distance (1 - cosSim) threshold for cross-session speaker recognition on WeSpeaker v2.
  /// Same speaker across recordings typically scores 0.15–0.42; different speakers score 0.62–0.98.
  static let defaultMatchThreshold: Float = 0.48

  /// Minimum separation between top-1 and top-2 distinct profiles to prevent ambiguous mislabeling.
  static let defaultAmbiguityMargin: Float = 0.06

  private let lock = NSLock()
  private let fileURL: URL
  private var profiles: [VoiceprintProfile] = []
  private var loaded = false

  init(fileURL: URL = VoiceprintStore.defaultFileURL) {
    self.fileURL = fileURL
  }

  static var defaultFileURL: URL {
    let appSupport =
      FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
      ?? FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support", isDirectory: true)
    return appSupport
      .appendingPathComponent("VibeMic", isDirectory: true)
      .appendingPathComponent("voiceprints.json")
  }

  func allProfiles() -> [VoiceprintProfile] {
    lock.lock()
    defer { lock.unlock() }
    ensureLoadedLocked()
    return profiles
  }

  func profile(named name: String) -> VoiceprintProfile? {
    let normalized = Self.cleanName(name)
    guard !normalized.isEmpty else { return nil }
    lock.lock()
    defer { lock.unlock() }
    ensureLoadedLocked()
    return profiles.first { $0.name.caseInsensitiveCompare(normalized) == .orderedSame }
  }

  /// Enrolls a new speaker profile or refines an existing one with a weighted running centroid.
  @discardableResult
  func enroll(name: String, embedding: [Float]) -> VoiceprintProfile? {
    let clean = Self.cleanName(name)
    guard !clean.isEmpty, let norm = LocalSpeakerDiarizer.l2Normalize(embedding) else { return nil }

    lock.lock()
    defer { lock.unlock() }
    ensureLoadedLocked()

    let now = Date()
    if let idx = profiles.firstIndex(where: { $0.name.caseInsensitiveCompare(clean) == .orderedSame })
    {
      var existing = profiles[idx]
      if existing.embedding.count == norm.count {
        // Cap historical weight at 8 so voiceprint stays stable yet adapts gently across mics/rooms.
        let prevW = Float(min(max(1, existing.sampleCount), 8))
        let totalW = prevW + 1.0
        var blended = [Float](repeating: 0, count: norm.count)
        for d in 0..<norm.count {
          blended[d] = (existing.embedding[d] * prevW + norm[d]) / totalW
        }
        existing.embedding = LocalSpeakerDiarizer.l2Normalize(blended) ?? norm
      } else {
        existing.embedding = norm
      }
      existing.name = clean
      existing.sampleCount += 1
      existing.updatedAt = now
      profiles[idx] = existing
      saveLocked()
      return existing
    }

    let usedColors = Set(profiles.map(\.colorIndex))
    let paletteCount = 6
    let nextColor = (0..<paletteCount).first { !usedColors.contains($0) } ?? (profiles.count % paletteCount)
    let created = VoiceprintProfile(
      id: UUID().uuidString,
      name: clean,
      embedding: norm,
      sampleCount: 1,
      colorIndex: nextColor,
      updatedAt: now)
    profiles.append(created)
    saveLocked()
    return created
  }

  @discardableResult
  func rename(id: String, newName: String) -> VoiceprintProfile? {
    let clean = Self.cleanName(newName)
    guard !clean.isEmpty else { return nil }

    lock.lock()
    defer { lock.unlock() }
    ensureLoadedLocked()

    guard let idx = profiles.firstIndex(where: { $0.id == id }) else { return nil }
    // If another profile already uses `newName`, merge their centroids cleanly instead of duplicating.
    if let dupIdx = profiles.firstIndex(where: {
      $0.id != id && $0.name.caseInsensitiveCompare(clean) == .orderedSame
    }) {
      let src = profiles[idx]
      var dst = profiles[dupIdx]
      if src.embedding.count == dst.embedding.count {
        let wA = Float(max(1, dst.sampleCount))
        let wB = Float(max(1, src.sampleCount))
        var merged = [Float](repeating: 0, count: dst.embedding.count)
        for d in 0..<merged.count {
          merged[d] = (dst.embedding[d] * wA + src.embedding[d] * wB) / (wA + wB)
        }
        dst.embedding = LocalSpeakerDiarizer.l2Normalize(merged) ?? dst.embedding
      }
      dst.name = clean
      dst.sampleCount += src.sampleCount
      dst.updatedAt = Date()
      profiles[dupIdx] = dst
      profiles.remove(at: idx)
      saveLocked()
      return dst
    }

    profiles[idx].name = clean
    profiles[idx].updatedAt = Date()
    let updated = profiles[idx]
    saveLocked()
    return updated
  }

  func delete(id: String) {
    lock.lock()
    defer { lock.unlock() }
    ensureLoadedLocked()
    let before = profiles.count
    profiles.removeAll { $0.id == id }
    if profiles.count != before {
      saveLocked()
    }
  }

  /// Pure, unit-testable 1-to-1 cosine voiceprint matcher mapping cluster speaker keys to profiles.
  static func matchClusterEmbeddings(
    _ clusterEmbeddings: [String: [Float]],
    profiles: [VoiceprintProfile],
    threshold: Float = defaultMatchThreshold,
    margin: Float = defaultAmbiguityMargin
  ) -> [String: VoiceprintProfile] {
    guard !clusterEmbeddings.isEmpty, !profiles.isEmpty else { return [:] }

    struct Candidate {
      let speakerKey: String
      let profile: VoiceprintProfile
      let distance: Float
    }

    var candidates: [Candidate] = []
    for (spkKey, rawEmb) in clusterEmbeddings {
      guard let emb = LocalSpeakerDiarizer.l2Normalize(rawEmb) else { continue }
      var scored: [(profile: VoiceprintProfile, dist: Float)] = []
      scored.reserveCapacity(profiles.count)
      for profile in profiles where profile.embedding.count == emb.count {
        let d = LocalSpeakerDiarizer.cosineDistance(emb, profile.embedding)
        scored.append((profile, d))
      }
      scored.sort { $0.dist < $1.dist }
      guard let best = scored.first, best.dist <= threshold else { continue }
      if scored.count >= 2, (scored[1].dist - best.dist) < margin {
        // Ambiguous between two closely matching voices — stay generic rather than mislabeling.
        continue
      }
      candidates.append(Candidate(speakerKey: spkKey, profile: best.profile, distance: best.dist))
    }

    // Greedy 1-to-1 assignment in ascending cosine distance order so one person is never assigned
    // to two distinct speakers within the same clip.
    candidates.sort { $0.distance < $1.distance }
    var matched: [String: VoiceprintProfile] = [:]
    var usedProfileIDs: Set<String> = []
    for c in candidates {
      guard matched[c.speakerKey] == nil, !usedProfileIDs.contains(c.profile.id) else { continue }
      matched[c.speakerKey] = c.profile
      usedProfileIDs.insert(c.profile.id)
    }
    return matched
  }

  static func cleanName(_ raw: String) -> String {
    raw.trimmingCharacters(in: .whitespacesAndNewlines)
      .replacingOccurrences(of: "\n", with: " ")
  }

  private func ensureLoadedLocked() {
    guard !loaded else { return }
    loaded = true
    guard let data = try? Data(contentsOf: fileURL) else { return }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    if let decoded = try? decoder.decode([VoiceprintProfile].self, from: data) {
      profiles = decoded
    }
  }

  private func saveLocked() {
    let dir = fileURL.deletingLastPathComponent()
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    encoder.dateEncodingStrategy = .iso8601
    if let data = try? encoder.encode(profiles) {
      try? data.write(to: fileURL, options: .atomic)
    }
  }
}

/// Captures a short 5-second 16 kHz mono voice sample from the DJI Mic (or default input) for
/// direct one-click voiceprint enrollment in settings.
nonisolated final class VoiceprintSampleRecorder: @unchecked Sendable {
  private let queue = DispatchQueue(label: "mic3.voiceprint.recorder", qos: .userInitiated)
  private var engine: AVAudioEngine?
  private var converter: AVAudioConverter?
  private var samples: [Float] = []
  private var targetSamples = 80_000  // 5.0s @ 16 kHz
  private var active = false
  private var onProgress: (@Sendable (Double, Float) -> Void)?
  private var onComplete: (@Sendable (Result<URL, Error>) -> Void)?

  private static let format16k = AVAudioFormat(
    commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!

  func start(
    durationSeconds: Double = 5.0,
    preferredDeviceID: AudioObjectID? = nil,
    onProgress: @escaping @Sendable (Double, Float) -> Void,
    onComplete: @escaping @Sendable (Result<URL, Error>) -> Void
  ) {
    queue.async { [self] in
      stopLocked(notifyCancel: false)
      self.samples = []
      self.targetSamples = max(32_000, Int((durationSeconds * 16_000).rounded()))
      self.samples.reserveCapacity(self.targetSamples + 4096)
      self.onProgress = onProgress
      self.onComplete = onComplete

      do {
        let engine = AVAudioEngine()
        let input = engine.inputNode
        if let devID = preferredDeviceID, let audioUnit = input.audioUnit {
          var target = devID
          _ = AudioUnitSetProperty(
            audioUnit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
            &target, UInt32(MemoryLayout<AudioObjectID>.size))
        }
        let hwFormat = input.outputFormat(forBus: 0)
        guard hwFormat.sampleRate > 0, hwFormat.channelCount > 0 else {
          throw NSError(
            domain: "VibeMic.Voiceprint", code: 1,
            userInfo: [NSLocalizedDescriptionKey: "无法打开麦克风设备"])
        }
        let monoHw = AVAudioFormat(
          commonFormat: .pcmFormatFloat32, sampleRate: hwFormat.sampleRate, channels: 1,
          interleaved: false)!
        converter =
          hwFormat.sampleRate == 16_000
          ? nil : AVAudioConverter(from: monoHw, to: Self.format16k)

        input.installTap(onBus: 0, bufferSize: 2048, format: hwFormat) { [weak self] buffer, _ in
          guard let self else { return }
          let mono = VoiceActivityDetector.smartMonoSamples(from: buffer)
          let rate = buffer.format.sampleRate
          self.queue.async { self.ingestLocked(mono, sampleRate: rate) }
        }
        engine.prepare()
        try engine.start()
        self.engine = engine
        self.active = true
      } catch {
        let cb = self.onComplete
        stopLocked(notifyCancel: false)
        cb?(.failure(error))
      }
    }
  }

  func cancel() {
    queue.async { [self] in
      stopLocked(notifyCancel: false)
    }
  }

  private func ingestLocked(_ mono: [Float], sampleRate: Double) {
    guard active, !mono.isEmpty else { return }
    let pcm16k: [Float]
    if let converter {
      pcm16k = VoiceActivityDetector.resampleTo16k(
        mono, fromRate: sampleRate, converter: converter, targetFormat: Self.format16k)
    } else {
      pcm16k = mono
    }
    guard !pcm16k.isEmpty else { return }
    samples.append(contentsOf: pcm16k)

    var sumSq: Float = 0
    for s in pcm16k { sumSq += s * s }
    let rms = sqrt(sumSq / Float(pcm16k.count))
    let db = 20 * log10(max(rms, 1e-6))
    let level = max(0, min(1, (db + 55) / 45))
    let progress = min(1.0, Double(samples.count) / Double(targetSamples))
    onProgress?(progress, level)

    if samples.count >= targetSamples {
      finishLocked()
    }
  }

  private func finishLocked() {
    let captured = Array(samples.prefix(targetSamples))
    let cb = onComplete
    stopLocked(notifyCancel: false)

    let tmpURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("vibemic-voiceprint-\(UUID().uuidString).wav")
    do {
      let file = try AVAudioFile(
        forWriting: tmpURL, settings: Self.format16k.settings,
        commonFormat: .pcmFormatFloat32, interleaved: false)
      guard
        let buf = AVAudioPCMBuffer(
          pcmFormat: Self.format16k, frameCapacity: AVAudioFrameCount(captured.count))
      else {
        throw NSError(
          domain: "VibeMic.Voiceprint", code: 2,
          userInfo: [NSLocalizedDescriptionKey: "无法分配音频缓冲区"])
      }
      buf.frameLength = AVAudioFrameCount(captured.count)
      if let dst = buf.floatChannelData?[0] {
        captured.withUnsafeBufferPointer { src in
          dst.update(from: src.baseAddress!, count: captured.count)
        }
      }
      try file.write(from: buf)
      cb?(.success(tmpURL))
    } catch {
      cb?(.failure(error))
    }
  }

  private func stopLocked(notifyCancel: Bool) {
    active = false
    if let engine {
      engine.inputNode.removeTap(onBus: 0)
      engine.stop()
    }
    engine = nil
    converter = nil
    samples.removeAll(keepingCapacity: false)
    onProgress = nil
    if !notifyCancel {
      onComplete = nil
    }
  }
}
