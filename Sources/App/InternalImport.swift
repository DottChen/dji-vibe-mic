import AVFoundation
import Foundation

nonisolated struct InternalRecordingFile: Equatable, Sendable {
  let url: URL
  let fileName: String
  let fileSize: Int64
  let startDate: Date
  let duration: Double
  let fingerprint: String
  let groupKey: String
  let variantRank: Int
}

/// Discovers DJI Mic 3 transmitter mass-storage volumes, deduplicates dual-file (_enh/_orig)
/// recordings, filters accidental button-click clips (< 2s), and detects overlap with live audio.
nonisolated enum InternalRecordingImporter {
  static let minimumDurationSeconds: Double = 2.0

  /// Finds mounted removable volumes that look like a DJI Mic 3 transmitter drive.
  static func mountedDJIVolumes() -> [URL] {
    let keys: [URLResourceKey] = [
      .volumeNameKey, .volumeIsRemovableKey, .volumeIsEjectableKey, .volumeIsLocalKey,
    ]
    guard
      let volumes = FileManager.default.mountedVolumeURLs(
        includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes])
    else { return [] }
    return volumes.filter { volume in
      guard volume.path != "/" else { return false }
      let values = try? volume.resourceValues(forKeys: Set(keys))
      let removable = (values?.volumeIsRemovable ?? false) || (values?.volumeIsEjectable ?? false)
      let name = (values?.volumeName ?? volume.lastPathComponent).uppercased()
      if name.contains("DJI") && (removable || name.contains("MIC")) {
        return true
      }
      guard removable else { return false }
      return looksLikeDJIRecordingRoot(volume)
    }
  }

  /// Checks whether a directory contains DJI Mic 3 internal recording folders or WAV files.
  static func looksLikeDJIRecordingRoot(_ directory: URL) -> Bool {
    guard
      let entries = try? FileManager.default.contentsOfDirectory(
        at: directory, includingPropertiesForKeys: [.isDirectoryKey],
        options: [.skipsHiddenFiles])
    else { return false }
    for entry in entries {
      let name = entry.lastPathComponent
      if name.range(of: #"^(TX\d*_MIC\d+|DJI_Audio)"#, options: [.regularExpression, .caseInsensitive])
        != nil
      {
        return true
      }
      if name.lowercased().hasSuffix(".wav"),
        name.range(of: #"^(TX\d+_MIC\d+|DJI_\d+)_\d{8}_\d{6}"#, options: [.regularExpression, .caseInsensitive])
          != nil
      {
        return true
      }
    }
    return false
  }

  /// Scans a directory (volume root or user-picked folder) for valid DJI internal WAV files,
  /// deduplicating dual-file (_enh vs _orig) pairs and filtering < 2s button-click clips.
  static func scanRecordings(in root: URL) -> [InternalRecordingFile] {
    guard
      let enumerator = FileManager.default.enumerator(
        at: root,
        includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .creationDateKey, .contentModificationDateKey],
        options: [.skipsHiddenFiles, .skipsPackageDescendants])
    else { return [] }

    var rawFiles: [InternalRecordingFile] = []
    for case let url as URL in enumerator {
      let name = url.lastPathComponent
      if name.hasPrefix("._") || name.hasPrefix(".") { continue }
      guard url.pathExtension.lowercased() == "wav" else { continue }
      let values = try? url.resourceValues(
        forKeys: [.isRegularFileKey, .fileSizeKey, .creationDateKey, .contentModificationDateKey])
      guard values?.isRegularFile == true else { continue }
      let size = Int64(values?.fileSize ?? 0)
      guard size > 4096 else { continue }

      guard let duration = audioDuration(of: url), duration >= minimumDurationSeconds else {
        continue
      }
      let startDate = parseStartDate(
        fileName: name,
        creationDate: values?.creationDate,
        modificationDate: values?.contentModificationDate,
        duration: duration)
      let (baseKey, rank) = dualFileGroup(for: url)
      let fingerprint = "\(baseKey)|\(Int(startDate.timeIntervalSince1970))|\(Int(duration.rounded()))"
      rawFiles.append(
        InternalRecordingFile(
          url: url,
          fileName: name,
          fileSize: size,
          startDate: startDate,
          duration: duration,
          fingerprint: fingerprint,
          groupKey: baseKey,
          variantRank: rank))
    }

    return deduplicateDualFiles(rawFiles).sorted { $0.startDate < $1.startDate }
  }

  /// Keeps one file per dual-file recording pair, preferring enhanced (_enh/_edit) over raw (_orig).
  static func deduplicateDualFiles(_ files: [InternalRecordingFile]) -> [InternalRecordingFile] {
    var bestByGroup: [String: InternalRecordingFile] = [:]
    for file in files {
      if let current = bestByGroup[file.groupKey] {
        if file.variantRank > current.variantRank
          || (file.variantRank == current.variantRank && file.fileSize > current.fileSize)
        {
          bestByGroup[file.groupKey] = file
        }
      } else {
        bestByGroup[file.groupKey] = file
      }
    }
    return Array(bestByGroup.values).sorted { $0.startDate < $1.startDate }
  }

  /// Extracts recording start date from DJI filename (e.g. `TX01_MIC002_20261231_123015_orig.wav`).
  static func parseStartDate(
    fileName: String,
    creationDate: Date?,
    modificationDate: Date?,
    duration: Double,
    timeZone: TimeZone = .current
  ) -> Date {
    let stem = (fileName as NSString).deletingPathExtension
    let pattern = #"(20\d{2})(\d{2})(\d{2})[_-](\d{2})(\d{2})(\d{2})"#
    if let regex = try? NSRegularExpression(pattern: pattern),
      let match = regex.firstMatch(in: stem, range: NSRange(stem.startIndex..., in: stem))
    {
      func intAt(_ idx: Int) -> Int? {
        guard let range = Range(match.range(at: idx), in: stem) else { return nil }
        return Int(stem[range])
      }
      if let y = intAt(1), let mo = intAt(2), let d = intAt(3),
        let h = intAt(4), let mi = intAt(5), let s = intAt(6)
      {
        var comps = DateComponents()
        comps.calendar = Calendar(identifier: .gregorian)
        comps.timeZone = timeZone
        comps.year = y
        comps.month = mo
        comps.day = d
        comps.hour = h
        comps.minute = mi
        comps.second = s
        if let parsed = comps.date { return parsed }
      }
    }
    if let created = creationDate { return created }
    if let modified = modificationDate { return modified.addingTimeInterval(-duration) }
    return Date()
  }

  /// Strips `_orig` / `_enh` / `_edit` suffixes so dual-file pairs map to the same group key.
  static func dualFileGroup(for url: URL) -> (groupKey: String, variantRank: Int) {
    let stem = url.deletingPathExtension().lastPathComponent
    let parent = url.deletingLastPathComponent().lastPathComponent
    let lower = stem.lowercased()
    let suffixes: [(String, Int)] = [
      ("_enhanced", 3), ("_enh", 3), ("_edit", 2),
      ("_orig", 1), ("_ori", 1), ("_raw", 1),
    ]
    for (suffix, rank) in suffixes where lower.hasSuffix(suffix) {
      let base = String(stem.dropLast(suffix.count))
      return ("\(parent)/\(base)".lowercased(), rank)
    }
    return ("\(parent)/\(stem)".lowercased(), 2)
  }

  /// Returns true when an internal voice span substantially overlaps existing live mic segments
  /// (for example, when internal recording ran simultaneously while connected to the Mac).
  static func overlapsLive(
    start: Date,
    end: Date,
    liveSegments: [DailySegment],
    clockToleranceSeconds: Double = 2.0,
    threshold: Double = 0.65
  ) -> Bool {
    let duration = end.timeIntervalSince(start)
    guard duration > 0.1 else { return true }
    let intervals: [(Double, Double)] = liveSegments
      .filter { $0.source == .live }
      .compactMap { seg in
        let s = max(start.timeIntervalSince1970, seg.startDate.timeIntervalSince1970 - clockToleranceSeconds)
        let e = min(end.timeIntervalSince1970, seg.endDate.timeIntervalSince1970 + clockToleranceSeconds)
        return e > s ? (s, e) : nil
      }
      .sorted { $0.0 < $1.0 }
    guard !intervals.isEmpty else { return false }

    // Merge overlapping intervals so double-covered live chunks are never counted twice.
    var merged: [(Double, Double)] = [intervals[0]]
    for next in intervals.dropFirst() {
      if next.0 <= merged[merged.count - 1].1 {
        merged[merged.count - 1].1 = max(merged[merged.count - 1].1, next.1)
      } else {
        merged.append(next)
      }
    }
    let covered = merged.reduce(0.0) { $0 + ($1.1 - $1.0) }
    return (covered / duration) >= threshold
  }

  private static func audioDuration(of url: URL) -> Double? {
    guard let file = try? AVAudioFile(forReading: url), file.processingFormat.sampleRate > 0 else {
      return nil
    }
    return Double(file.length) / file.processingFormat.sampleRate
  }
}
