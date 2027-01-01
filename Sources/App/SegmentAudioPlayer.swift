import AVFoundation
import Combine
import Foundation

/// Lightweight main-actor audio player that plays any `DailySegment` slice directly from a day's
/// merged M4A (`YYYY-MM-DD-merged.m4a`) using its exact `[mergedOffset, mergedOffset + mergedDuration]`.
final class SegmentAudioPlayer: ObservableObject {
  @Published private(set) var playingSegmentID: String?
  @Published private(set) var isPlaying = false
  @Published private(set) var currentTime: Double = 0
  @Published private(set) var duration: Double = 0

  private var player: AVPlayer?
  private var loadedURL: URL?
  private var timeObserver: Any?
  private var endObserver: NSObjectProtocol?
  private var activeStartOffset: Double = 0
  private var activeEndOffset: Double = 0

  var progress: Double {
    guard duration > 0.01 else { return 0 }
    return min(1, max(0, currentTime / duration))
  }

  func isPlayingSegment(_ segmentID: String) -> Bool {
    playingSegmentID == segmentID && isPlaying
  }

  func isLoadedSegment(_ segmentID: String) -> Bool {
    playingSegmentID == segmentID
  }

  func togglePlay(segment: DailySegment, mergedAudioURL: URL) {
    guard FileManager.default.fileExists(atPath: mergedAudioURL.path),
      segment.mergedDuration > 0.05
    else { return }

    if playingSegmentID == segment.id, let player {
      if isPlaying {
        player.pause()
        isPlaying = false
      } else {
        if currentTime >= max(0, duration - 0.08) {
          let start = CMTime(seconds: activeStartOffset, preferredTimescale: 600)
          player.seek(to: start, toleranceBefore: .zero, toleranceAfter: .zero)
          currentTime = 0
        }
        player.play()
        isPlaying = true
      }
      return
    }

    startSegment(segment, audioURL: mergedAudioURL)
  }

  func seek(toFraction fraction: Double) {
    guard let player, duration > 0 else { return }
    let clamped = min(1, max(0, fraction))
    let rel = clamped * duration
    let target = CMTime(seconds: activeStartOffset + rel, preferredTimescale: 600)
    currentTime = rel
    player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
  }

  func stop() {
    if let player, let obs = timeObserver {
      player.removeTimeObserver(obs)
      timeObserver = nil
    }
    if let endObserver {
      NotificationCenter.default.removeObserver(endObserver)
      self.endObserver = nil
    }
    player?.pause()
    player = nil
    loadedURL = nil
    playingSegmentID = nil
    isPlaying = false
    currentTime = 0
    duration = 0
    activeStartOffset = 0
    activeEndOffset = 0
  }

  private func startSegment(_ segment: DailySegment, audioURL: URL) {
    let startSec = max(0, segment.mergedOffset)
    let durSec = max(0.1, segment.mergedDuration)
    let endSec = startSec + durSec

    if loadedURL != audioURL || player == nil {
      stop()
      let item = AVPlayerItem(url: audioURL)
      let newPlayer = AVPlayer(playerItem: item)
      player = newPlayer
      loadedURL = audioURL
      attachObservers(to: newPlayer, item: item)
    } else if let item = player?.currentItem {
      if let endObserver {
        NotificationCenter.default.removeObserver(endObserver)
        self.endObserver = nil
      }
      endObserver = NotificationCenter.default.addObserver(
        forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated { self?.handleSegmentEnded() }
      }
    }

    guard let player, let item = player.currentItem else { return }
    activeStartOffset = startSec
    activeEndOffset = endSec
    playingSegmentID = segment.id
    duration = durSec
    currentTime = 0

    item.forwardPlaybackEndTime = CMTime(seconds: endSec, preferredTimescale: 600)
    let startTime = CMTime(seconds: startSec, preferredTimescale: 600)
    player.seek(to: startTime, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
      DispatchQueue.main.async {
        guard let self, self.playingSegmentID == segment.id else { return }
        self.player?.play()
        self.isPlaying = true
      }
    }
  }

  private func attachObservers(to player: AVPlayer, item: AVPlayerItem) {
    let interval = CMTime(seconds: 0.05, preferredTimescale: 600)
    timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) {
      [weak self] time in
      MainActor.assumeIsolated {
        guard let self, self.playingSegmentID != nil else { return }
        let sec = time.seconds
        guard sec.isFinite else { return }
        let rel = sec - self.activeStartOffset
        self.currentTime = min(self.duration, max(0, rel))
        if sec >= self.activeEndOffset - 0.02 && self.isPlaying {
          self.handleSegmentEnded()
        }
      }
    }

    endObserver = NotificationCenter.default.addObserver(
      forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.handleSegmentEnded() }
    }
  }

  private func handleSegmentEnded() {
    player?.pause()
    isPlaying = false
    currentTime = 0
    playingSegmentID = nil
  }
}
