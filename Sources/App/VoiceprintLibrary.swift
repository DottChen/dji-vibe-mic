import AVFoundation
import CoreAudio
import Foundation

/// A single confirmed L2-normalized 256-dim WeSpeaker voiceprint exemplar belonging to a speaker.
/// Keeping up to 12 diverse exemplars (across rooms, microphones, and languages) prevents centroid
/// blurring while allowing exact undo by `segmentID` if the user later corrects a mislabeled clip.
nonisolated struct VoiceprintSample: Codable, Equatable, Sendable, Identifiable {
  let id: String
  var embedding: [Float]
  var weight: Float
  var source: String
  var segmentID: String?
  var createdAt: Date

  init(
    id: String = UUID().uuidString,
    embedding: [Float],
    weight: Float = 1.0,
    source: String = "timeline",
    segmentID: String? = nil,
    createdAt: Date = Date()
  ) {
    self.id = id
    self.embedding = embedding
    self.weight = weight
    self.source = source
    self.segmentID = segmentID
    self.createdAt = createdAt
  }
}

/// A hard counter-example recorded whenever the user corrects an auto-labeled speaker to someone
/// else (or clicks "Not this person"), preventing repeated false matches against the same voice.
nonisolated struct VoiceprintNegative: Codable, Equatable, Sendable, Identifiable {
  let id: String
  var embedding: [Float]
  var correctedTo: String?
  var segmentID: String?
  var createdAt: Date

  init(
    id: String = UUID().uuidString,
    embedding: [Float],
    correctedTo: String? = nil,
    segmentID: String? = nil,
    createdAt: Date = Date()
  ) {
    self.id = id
    self.embedding = embedding
    self.correctedTo = correctedTo
    self.segmentID = segmentID
    self.createdAt = createdAt
  }
}

/// A persistent named speaker voiceprint backed by multi-prototype WeSpeaker ResNet34-LM v2
/// embeddings, hard negative feedback, and per-speaker adaptive threshold calibration.
nonisolated struct VoiceprintProfile: Codable, Equatable, Sendable, Identifiable {
  /// Version 2 uses active-speech VAD + RMS normalization + 10s crossfade tiling (fixes zero-padding
  /// CMVN corruption present in v1 profiles from v0.3.7/v0.3.8).
  static let currentEmbeddingVersion = 2

  let id: String
  var name: String
  var embedding: [Float]
  var sampleCount: Int
  var colorIndex: Int
  var updatedAt: Date
  var embeddingVersion: Int
  var prototypes: [VoiceprintSample]
  var hardNegatives: [VoiceprintNegative]
  var calibratedThreshold: Float?
  var correctionCount: Int

  var needsRecalibration: Bool {
    embeddingVersion < Self.currentEmbeddingVersion
  }

  enum CodingKeys: String, CodingKey {
    case id, name, embedding, sampleCount, colorIndex, updatedAt
    case embeddingVersion, prototypes, hardNegatives, calibratedThreshold, correctionCount
  }

  init(
    id: String,
    name: String,
    embedding: [Float],
    sampleCount: Int,
    colorIndex: Int,
    updatedAt: Date,
    embeddingVersion: Int = VoiceprintProfile.currentEmbeddingVersion,
    prototypes: [VoiceprintSample]? = nil,
    hardNegatives: [VoiceprintNegative] = [],
    calibratedThreshold: Float? = nil,
    correctionCount: Int = 0
  ) {
    self.id = id
    self.name = name
    self.embedding = embedding
    self.sampleCount = sampleCount
    self.colorIndex = colorIndex
    self.updatedAt = updatedAt
    self.embeddingVersion = embeddingVersion
    if let prototypes {
      self.prototypes = prototypes
    } else if !embedding.isEmpty {
      self.prototypes = [
        VoiceprintSample(
          embedding: embedding,
          weight: Float(max(1, min(sampleCount, 4))),
          source: "seed",
          createdAt: updatedAt)
      ]
    } else {
      self.prototypes = []
    }
    self.hardNegatives = hardNegatives
    self.calibratedThreshold = calibratedThreshold
    self.correctionCount = correctionCount
  }

  /// Backward-compatible decode: v0.3.7/v0.3.8 JSON files lacking `embeddingVersion` default to `1`
  /// (`needsRecalibration = true`) so stale zero-padded vectors never mislabel v2 audio.
  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    id = try c.decode(String.self, forKey: .id)
    name = try c.decode(String.self, forKey: .name)
    embedding = try c.decode([Float].self, forKey: .embedding)
    sampleCount = (try? c.decode(Int.self, forKey: .sampleCount)) ?? 1
    colorIndex = (try? c.decode(Int.self, forKey: .colorIndex)) ?? 0
    updatedAt = (try? c.decode(Date.self, forKey: .updatedAt)) ?? Date()
    embeddingVersion = (try? c.decode(Int.self, forKey: .embeddingVersion)) ?? 1
    if let decodedProtos = try? c.decodeIfPresent([VoiceprintSample].self, forKey: .prototypes),
      !decodedProtos.isEmpty
    {
      prototypes = decodedProtos
    } else if !embedding.isEmpty {
      prototypes = [
        VoiceprintSample(
          embedding: embedding,
          weight: Float(max(1, min(sampleCount, 4))),
          source: "legacy",
          createdAt: updatedAt)
      ]
    } else {
      prototypes = []
    }
    hardNegatives = (try? c.decodeIfPresent([VoiceprintNegative].self, forKey: .hardNegatives)) ?? []
    calibratedThreshold = try? c.decodeIfPresent(Float.self, forKey: .calibratedThreshold)
    correctionCount = (try? c.decodeIfPresent(Int.self, forKey: .correctionCount)) ?? 0
  }
}

/// Compact per-speaker vector cached in `<dayKey>/.voiceprints.json` (version 2).
nonisolated struct CachedSpeakerEmbedding: Equatable, Sendable {
  let embedding: [Float]
  let activeSeconds: Double

  init(embedding: [Float], activeSeconds: Double = 2.0) {
    self.embedding = embedding
    self.activeSeconds = activeSeconds
  }
}

/// Thread-safe persistent store of named speaker voiceprint embeddings and continuous calibration
/// engine (multi-prototype scoring, hard-negative rejection, per-speaker adaptive thresholds).
nonisolated final class VoiceprintStore: @unchecked Sendable {
  static let shared = VoiceprintStore()

  /// Calibrated cosine distance (1 - cosSim) threshold for active-speech tiled WeSpeaker v2.
  /// Measured on real multi-voice benchmarks: same speaker = 0.10–0.27, different speakers = 0.39–0.98.
  static let defaultMatchThreshold: Float = 0.34

  /// Minimum per-profile calibrated threshold floor so negative feedback never collapses self-matching.
  static let minCalibratedThreshold: Float = 0.22

  /// Stricter threshold adjustment for short clips (0.85s–1.4s active speech) with higher variance.
  static let shortClipDurationCutoff: Double = 1.4
  static let shortClipThresholdPenalty: Float = 0.04

  /// Minimum separation between top-1 and top-2 distinct profiles to prevent ambiguous mislabeling.
  static let defaultAmbiguityMargin: Float = 0.08

  /// Hard negative rejection parameters: any clip within `hardNegativeRejectRadius` of a recorded
  /// counter-example (or closer to a counter-example than to the profile itself) is rejected.
  static let hardNegativeRejectRadius: Float = 0.22
  static let hardNegativeRelativeMargin: Float = 0.04

  private static let maxPrototypesPerProfile = 12
  private static let maxHardNegativesPerProfile = 16
  private static let prototypeMergeRadius: Float = 0.14
  private static let outlierDistanceThreshold: Float = 0.45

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

  /// Enrolls a new speaker profile or adds/reinforces a clean v2 prototype on an existing profile.
  @discardableResult
  func enroll(
    name: String,
    embedding: [Float],
    source: String = "timeline",
    segmentID: String? = nil,
    countAsCalibration: Bool = false
  ) -> VoiceprintProfile? {
    let clean = Self.cleanName(name)
    guard !clean.isEmpty, let norm = LocalSpeakerDiarizer.l2Normalize(embedding) else { return nil }

    lock.lock()
    defer { lock.unlock() }
    ensureLoadedLocked()

    let updated = enrollLocked(
      cleanName: clean, norm: norm, source: source, segmentID: segmentID,
      countAsCalibration: countAsCalibration)
    saveLocked()
    return updated
  }

  /// Continuous human-in-the-loop calibration triggered whenever the user edits, confirms, or rejects
  /// a speaker label on the timeline:
  /// - If `oldName` was a named profile different from `newName` (including `newName == nil` for
  ///   "Not this person"): removes any polluted prototype from `segmentID`, records a hard negative
  ///   on `oldName`, and tightens `oldName.calibratedThreshold` when it would have false-matched.
  /// - If `newName` is non-nil: adds/reinforces a clean prototype on `newName` (removing any stale
  ///   hard negative matching this voice) so future and historical clips match with higher accuracy.
  @discardableResult
  func recordCorrection(
    fromOldName oldRawName: String?,
    toNewName newRawName: String?,
    embedding: [Float],
    segmentID: String? = nil,
    source: String = "correction"
  ) -> (targetProfile: VoiceprintProfile?, rejectedProfile: VoiceprintProfile?) {
    guard let norm = LocalSpeakerDiarizer.l2Normalize(embedding) else { return (nil, nil) }
    let oldClean = oldRawName.flatMap { SpeakerIdentity.customName(for: $0) }.map(Self.cleanName)
    let newClean = newRawName.map(Self.cleanName).flatMap { $0.isEmpty ? nil : $0 }

    lock.lock()
    defer { lock.unlock() }
    ensureLoadedLocked()

    let now = Date()
    var rejectedProfile: VoiceprintProfile?
    var targetProfile: VoiceprintProfile?
    var mutated = false

    // 1. Negative feedback on previously assigned profile when user changed or rejected it.
    if let oldName = oldClean,
      newClean == nil || oldName.caseInsensitiveCompare(newClean!) != .orderedSame,
      let oldIdx = profiles.firstIndex(where: {
        $0.name.caseInsensitiveCompare(oldName) == .orderedSame
      })
    {
      var oldProf = profiles[oldIdx]
      // Undo any prototype previously enrolled from this exact segment (eliminates centroid pollution).
      if let segID = segmentID {
        let beforeCount = oldProf.prototypes.count
        oldProf.prototypes.removeAll { $0.segmentID == segID }
        if oldProf.prototypes.count < beforeCount {
          oldProf.sampleCount = max(1, oldProf.sampleCount - (beforeCount - oldProf.prototypes.count))
        }
      }

      if !oldProf.needsRecalibration {
        let prevDist = Self.rawProfileScore(embedding: norm, profile: oldProf)
        // Store hard negative (dedup within 0.12 so repeated corrections don't evict older ones).
        let alreadyNeg = oldProf.hardNegatives.contains { neg in
          neg.embedding.count == norm.count
            && LocalSpeakerDiarizer.cosineDistance(norm, neg.embedding) < 0.12
        }
        if !alreadyNeg {
          oldProf.hardNegatives.append(
            VoiceprintNegative(
              embedding: norm, correctedTo: newClean, segmentID: segmentID, createdAt: now))
          if oldProf.hardNegatives.count > Self.maxHardNegativesPerProfile {
            oldProf.hardNegatives.removeFirst(
              oldProf.hardNegatives.count - Self.maxHardNegativesPerProfile)
          }
        }
        // Adaptively tighten this speaker's acceptance threshold if it would have false-matched.
        let currentThresh = oldProf.calibratedThreshold ?? Self.defaultMatchThreshold
        if let prevDist, prevDist <= currentThresh {
          let tightened = max(Self.minCalibratedThreshold, min(currentThresh, prevDist - 0.03))
          oldProf.calibratedThreshold = tightened
        }
      }

      if !oldProf.prototypes.isEmpty {
        oldProf.embedding = Self.recomputeCentroid(from: oldProf.prototypes) ?? oldProf.embedding
      }
      oldProf.correctionCount += 1
      oldProf.updatedAt = now
      profiles[oldIdx] = oldProf
      rejectedProfile = oldProf
      mutated = true
    }

    // 2. Positive enrollment / reinforcement for target speaker (if user named or confirmed one).
    if let targetName = newClean {
      let isCalibrationFeedback = oldClean != nil
      targetProfile = enrollLocked(
        cleanName: targetName, norm: norm, source: source, segmentID: segmentID,
        countAsCalibration: isCalibrationFeedback)
      mutated = true
    }

    if mutated {
      saveLocked()
    }
    return (targetProfile, rejectedProfile)
  }

  @discardableResult
  func rename(id: String, newName: String) -> VoiceprintProfile? {
    let clean = Self.cleanName(newName)
    guard !clean.isEmpty else { return nil }

    lock.lock()
    defer { lock.unlock() }
    ensureLoadedLocked()

    guard let idx = profiles.firstIndex(where: { $0.id == id }) else { return nil }
    // If another profile already uses `newName`, merge their v2 prototypes & negatives cleanly.
    if let dupIdx = profiles.firstIndex(where: {
      $0.id != id && $0.name.caseInsensitiveCompare(clean) == .orderedSame
    }) {
      let src = profiles[idx]
      var dst = profiles[dupIdx]
      if !src.needsRecalibration && !dst.needsRecalibration {
        for proto in src.prototypes {
          Self.mergePrototype(proto, into: &dst.prototypes)
        }
        for neg in src.hardNegatives {
          let dup = dst.hardNegatives.contains {
            $0.embedding.count == neg.embedding.count
              && LocalSpeakerDiarizer.cosineDistance($0.embedding, neg.embedding) < 0.12
          }
          if !dup { dst.hardNegatives.append(neg) }
        }
        if dst.hardNegatives.count > Self.maxHardNegativesPerProfile {
          dst.hardNegatives = Array(dst.hardNegatives.suffix(Self.maxHardNegativesPerProfile))
        }
        if let c = Self.recomputeCentroid(from: dst.prototypes) {
          dst.embedding = c
        }
        if let tA = dst.calibratedThreshold, let tB = src.calibratedThreshold {
          dst.calibratedThreshold = min(tA, tB)
        } else {
          dst.calibratedThreshold = dst.calibratedThreshold ?? src.calibratedThreshold
        }
      } else if !src.needsRecalibration && dst.needsRecalibration {
        dst.embedding = src.embedding
        dst.embeddingVersion = src.embeddingVersion
        dst.prototypes = src.prototypes
        dst.hardNegatives = src.hardNegatives
        dst.calibratedThreshold = src.calibratedThreshold
      }
      dst.name = clean
      dst.sampleCount += src.sampleCount
      dst.correctionCount += src.correctionCount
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

  /// Pure, unit-testable 1-to-1 multi-prototype cosine voiceprint matcher with hard-negative
  /// rejection, per-profile adaptive thresholds, short-clip penalty, and ambiguity margin.
  static func matchClusterEmbeddings(
    _ clusterEmbeddings: [String: [Float]],
    profiles: [VoiceprintProfile],
    activeSecondsBySpeaker: [String: Double] = [:],
    threshold: Float = defaultMatchThreshold,
    margin: Float = defaultAmbiguityMargin
  ) -> [String: VoiceprintProfile] {
    guard !clusterEmbeddings.isEmpty, !profiles.isEmpty else { return [:] }
    let validProfiles = profiles.filter { !$0.needsRecalibration }
    guard !validProfiles.isEmpty else { return [:] }

    struct Candidate {
      let speakerKey: String
      let profile: VoiceprintProfile
      let distance: Float
    }

    var candidates: [Candidate] = []
    for (spkKey, rawEmb) in clusterEmbeddings {
      if let dur = activeSecondsBySpeaker[spkKey], dur > 0, dur < 0.85 {
        // Clip has < 0.85s active speech — too short for reliable cross-session recognition.
        continue
      }
      guard let emb = LocalSpeakerDiarizer.l2Normalize(rawEmb) else { continue }
      let clipPenalty: Float = {
        if let dur = activeSecondsBySpeaker[spkKey], dur > 0, dur < shortClipDurationCutoff {
          return shortClipThresholdPenalty
        }
        return 0
      }()

      var scored: [(profile: VoiceprintProfile, dist: Float, accepted: Bool)] = []
      scored.reserveCapacity(validProfiles.count)

      for profile in validProfiles {
        guard let score = rawProfileScore(embedding: emb, profile: profile) else { continue }
        let blockedByNegative = isRejectedByHardNegatives(
          embedding: emb, profileScore: score, profile: profile)
        let profileCap = min(threshold, profile.calibratedThreshold ?? threshold) - clipPenalty
        let accepted = !blockedByNegative && score <= max(minCalibratedThreshold - 0.02, profileCap)
        scored.append((profile, score, accepted))
      }

      scored.sort { $0.dist < $1.dist }
      guard let best = scored.first, best.accepted else { continue }
      // Even if runner-up was slightly above threshold, require a clean ambiguity margin so
      // two similar voices (or an ambiguous clip) stay generic instead of guessing.
      if scored.count >= 2, (scored[1].dist - best.dist) < margin {
        continue
      }
      candidates.append(Candidate(speakerKey: spkKey, profile: best.profile, distance: best.dist))
    }

    // Greedy 1-to-1 assignment in ascending distance order so one person is never assigned to
    // two distinct speakers within the same clip.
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

  /// Computes multi-prototype cosine distance score between `embedding` and `profile`.
  static func rawProfileScore(embedding: [Float], profile: VoiceprintProfile) -> Float? {
    let protos = profile.prototypes.filter { $0.embedding.count == embedding.count }
    if protos.isEmpty {
      guard profile.embedding.count == embedding.count else { return nil }
      return LocalSpeakerDiarizer.cosineDistance(embedding, profile.embedding)
    }
    var minProtoDist = Float.greatestFiniteMagnitude
    for p in protos {
      // Unconfirmed outlier prototypes (weight < 0.9) carry a small +0.04 caution penalty until reinforced.
      let penalty: Float = p.weight < 0.9 ? 0.04 : 0.0
      let d = LocalSpeakerDiarizer.cosineDistance(embedding, p.embedding) + penalty
      if d < minProtoDist { minProtoDist = d }
    }
    guard minProtoDist.isFinite else { return nil }
    if protos.count >= 2, profile.embedding.count == embedding.count {
      let centroidDist = LocalSpeakerDiarizer.cosineDistance(embedding, profile.embedding)
      return 0.75 * minProtoDist + 0.25 * centroidDist
    }
    return minProtoDist
  }

  static func isRejectedByHardNegatives(
    embedding: [Float], profileScore: Float, profile: VoiceprintProfile
  ) -> Bool {
    guard !profile.hardNegatives.isEmpty else { return false }
    for neg in profile.hardNegatives where neg.embedding.count == embedding.count {
      let dNeg = LocalSpeakerDiarizer.cosineDistance(embedding, neg.embedding)
      if dNeg < hardNegativeRejectRadius {
        return true
      }
      if dNeg + hardNegativeRelativeMargin < profileScore {
        return true
      }
    }
    return false
  }

  static func cleanName(_ raw: String) -> String {
    raw.trimmingCharacters(in: .whitespacesAndNewlines)
      .replacingOccurrences(of: "\n", with: " ")
  }

  // MARK: - Private Locked Helpers

  private func enrollLocked(
    cleanName clean: String,
    norm: [Float],
    source: String,
    segmentID: String?,
    countAsCalibration: Bool
  ) -> VoiceprintProfile {
    let now = Date()
    if let idx = profiles.firstIndex(where: { $0.name.caseInsensitiveCompare(clean) == .orderedSame })
    {
      var existing = profiles[idx]
      if existing.needsRecalibration {
        // Upgrade legacy v1 (zero-padded) profile cleanly: discard corrupted v1 vector and seed v2!
        let seed = VoiceprintSample(
          embedding: norm, weight: 1.0, source: source, segmentID: segmentID, createdAt: now)
        existing.embedding = norm
        existing.embeddingVersion = VoiceprintProfile.currentEmbeddingVersion
        existing.prototypes = [seed]
        existing.hardNegatives = []
        existing.calibratedThreshold = nil
        existing.sampleCount = 1
        existing.correctionCount += countAsCalibration ? 1 : 0
        existing.name = clean
        existing.updatedAt = now
        profiles[idx] = existing
        return existing
      }

      // Remove any conflicting hard negative on this profile if user changed their mind back.
      existing.hardNegatives.removeAll { neg in
        if let segID = segmentID, neg.segmentID == segID { return true }
        return neg.embedding.count == norm.count
          && LocalSpeakerDiarizer.cosineDistance(norm, neg.embedding) < 0.16
      }

      // Remove duplicate prototype from the same segment before inserting updated copy.
      if let segID = segmentID {
        existing.prototypes.removeAll { $0.segmentID == segID }
      }

      // Outlier guard: if clip is unusually far (> 0.45) from every existing confirmed prototype,
      // admit it with reduced initial weight (0.6) so a noisy/mixed click never hijacks the centroid.
      let confirmedProtos = existing.prototypes.filter { $0.weight >= 0.9 }
      let minExistingDist = confirmedProtos
        .filter { $0.embedding.count == norm.count }
        .map { LocalSpeakerDiarizer.cosineDistance(norm, $0.embedding) }
        .min()
      let initialWeight: Float =
        (confirmedProtos.count >= 2 && (minExistingDist ?? 0) > Self.outlierDistanceThreshold)
        ? 0.6 : 1.0

      let sample = VoiceprintSample(
        embedding: norm, weight: initialWeight, source: source, segmentID: segmentID, createdAt: now)
      Self.mergePrototype(sample, into: &existing.prototypes)

      if let centroid = Self.recomputeCentroid(from: existing.prototypes) {
        existing.embedding = centroid
      } else {
        existing.embedding = norm
      }
      existing.embeddingVersion = VoiceprintProfile.currentEmbeddingVersion
      existing.name = clean
      existing.sampleCount += 1
      if countAsCalibration {
        existing.correctionCount += 1
      }
      existing.updatedAt = now
      profiles[idx] = existing
      return existing
    }

    let usedColors = Set(profiles.map(\.colorIndex))
    let paletteCount = 6
    let nextColor =
      (0..<paletteCount).first { !usedColors.contains($0) } ?? (profiles.count % paletteCount)
    let seed = VoiceprintSample(
      embedding: norm, weight: 1.0, source: source, segmentID: segmentID, createdAt: now)
    let created = VoiceprintProfile(
      id: UUID().uuidString,
      name: clean,
      embedding: norm,
      sampleCount: 1,
      colorIndex: nextColor,
      updatedAt: now,
      embeddingVersion: VoiceprintProfile.currentEmbeddingVersion,
      prototypes: [seed],
      hardNegatives: [],
      calibratedThreshold: nil,
      correctionCount: countAsCalibration ? 1 : 0)
    profiles.append(created)
    return created
  }

  private static func mergePrototype(
    _ incoming: VoiceprintSample, into list: inout [VoiceprintSample]
  ) {
    // If very close to an existing prototype, reinforce it in-place to preserve slot diversity.
    var closestIdx: Int?
    var closestDist = Float.greatestFiniteMagnitude
    for (i, p) in list.enumerated() where p.embedding.count == incoming.embedding.count {
      let d = LocalSpeakerDiarizer.cosineDistance(incoming.embedding, p.embedding)
      if d < closestDist {
        closestDist = d
        closestIdx = i
      }
    }
    if let i = closestIdx, closestDist < prototypeMergeRadius {
      var cur = list[i]
      let wA = max(0.5, cur.weight)
      let wB = max(0.5, incoming.weight)
      var blended = [Float](repeating: 0, count: cur.embedding.count)
      for d in 0..<blended.count {
        blended[d] = (cur.embedding[d] * wA + incoming.embedding[d] * wB) / (wA + wB)
      }
      cur.embedding = LocalSpeakerDiarizer.l2Normalize(blended) ?? cur.embedding
      cur.weight = min(4.0, wA + (incoming.weight >= 0.9 ? 0.5 : 0.4))
      cur.createdAt = incoming.createdAt
      if let segID = incoming.segmentID { cur.segmentID = segID }
      list[i] = cur
      return
    }

    list.append(incoming)
    if list.count > maxPrototypesPerProfile {
      // Drop the lowest-weight, oldest prototype while keeping the strongest exemplars intact.
      if let dropIdx = list.indices.min(by: { a, b in
        if list[a].weight != list[b].weight { return list[a].weight < list[b].weight }
        return list[a].createdAt < list[b].createdAt
      }) {
        list.remove(at: dropIdx)
      }
    }
  }

  private static func recomputeCentroid(from prototypes: [VoiceprintSample]) -> [Float]? {
    guard !prototypes.isEmpty else { return nil }
    let confirmed = prototypes.filter { $0.weight >= 0.9 }
    let active = confirmed.count >= 2 ? confirmed : prototypes
    guard let dim = active.first?.embedding.count, dim > 0 else { return nil }
    var sum = [Float](repeating: 0, count: dim)
    var totalW: Float = 0
    for p in active where p.embedding.count == dim {
      let w = max(0.25, p.weight)
      for d in 0..<dim { sum[d] += p.embedding[d] * w }
      totalW += w
    }
    guard totalW > 0 else { return nil }
    return LocalSpeakerDiarizer.l2Normalize(sum)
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

/// Compact versioned per-day sidecar cache (`<root>/<YYYY-MM-DD>/.voiceprints.json`) storing clean
/// v2 256-dim WeSpeaker embeddings as single-line Base64 Float32 payloads plus active speech seconds.
/// Automatically ignores stale v1 (zero-padded) caches so upgraded builds extract clean v2 vectors.
nonisolated enum DayEmbeddingCache {
  static let currentVersion = 2

  private struct EncodedEntry: Codable {
    let b64: String
    let activeSeconds: Double
  }

  private struct CacheEnvelope: Codable {
    let version: Int
    let segments: [String: [String: EncodedEntry]]
  }

  static func cacheURL(root: URL, dayKey: String) -> URL {
    DailyStorage.dayDirectory(root: root, dayKey: dayKey)
      .appendingPathComponent(".voiceprints.json")
  }

  /// Loads clean v2 `[segmentID: [speakerKey: CachedSpeakerEmbedding]]` from `<dayKey>/.voiceprints.json`.
  /// Legacy unversioned v1 files (and legacy inline `DailySegment.speakerEmbeddings`) are intentionally
  /// ignored so corrupted zero-padded vectors are automatically replaced with clean tiled v2 vectors.
  static func load(root: URL, dayKey: String) -> [String: [String: CachedSpeakerEmbedding]] {
    let url = cacheURL(root: root, dayKey: dayKey)
    guard let data = try? Data(contentsOf: url),
      let envelope = try? JSONDecoder().decode(CacheEnvelope.self, from: data),
      envelope.version == currentVersion
    else { return [:] }

    var result: [String: [String: CachedSpeakerEmbedding]] = [:]
    result.reserveCapacity(envelope.segments.count)
    for (segID, spkMap) in envelope.segments {
      var decoded: [String: CachedSpeakerEmbedding] = [:]
      for (spk, entry) in spkMap {
        if let vec = decodeBase64Floats(entry.b64) {
          decoded[spk] = CachedSpeakerEmbedding(
            embedding: vec, activeSeconds: entry.activeSeconds)
        }
      }
      if !decoded.isEmpty {
        result[segID] = decoded
      }
    }
    return result
  }

  static func save(
    _ cache: [String: [String: CachedSpeakerEmbedding]], root: URL, dayKey: String
  ) {
    let dir = DailyStorage.dayDirectory(root: root, dayKey: dayKey)
    try? DailyStorage.ensureDirectory(dir)
    var encoded: [String: [String: EncodedEntry]] = [:]
    encoded.reserveCapacity(cache.count)
    for (segID, spkMap) in cache where !spkMap.isEmpty {
      var entries: [String: EncodedEntry] = [:]
      for (spk, item) in spkMap where !item.embedding.isEmpty {
        entries[spk] = EncodedEntry(
          b64: encodeBase64Floats(item.embedding),
          activeSeconds: item.activeSeconds)
      }
      if !entries.isEmpty {
        encoded[segID] = entries
      }
    }
    let envelope = CacheEnvelope(version: currentVersion, segments: encoded)
    if let data = try? JSONEncoder().encode(envelope) {
      try? data.write(to: cacheURL(root: root, dayKey: dayKey), options: .atomic)
    }
  }

  static func encodeBase64Floats(_ floats: [Float]) -> String {
    let littleEndian = floats.map { $0.bitPattern.littleEndian }
    return littleEndian.withUnsafeBytes { Data($0).base64EncodedString() }
  }

  static func decodeBase64Floats(_ base64: String) -> [Float]? {
    guard let data = Data(base64Encoded: base64),
      !data.isEmpty,
      data.count.isMultiple(of: MemoryLayout<UInt32>.stride)
    else { return nil }
    let count = data.count / MemoryLayout<UInt32>.stride
    return data.withUnsafeBytes { raw in
      let ptr = raw.bindMemory(to: UInt32.self)
      var out = [Float](repeating: 0, count: count)
      for i in 0..<count {
        out[i] = Float(bitPattern: UInt32(littleEndian: ptr[i]))
      }
      return out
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
