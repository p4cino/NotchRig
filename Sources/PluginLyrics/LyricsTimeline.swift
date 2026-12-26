import Foundation
import PluginMediaCore

extension SyncedLyrics {
  static let timelineEpsilon: TimeInterval = 1e-6

  /// Returns the greatest index `i` with `lines[i].timestamp <= elapsed + Self.timelineEpsilon`,
  /// or `nil` when `lines` is empty, `elapsed` is non-finite, or playback is before the first line.
  func activeLineIndex(at elapsed: TimeInterval) -> Int? {
    guard !lines.isEmpty, elapsed.isFinite else { return nil }
    let target = elapsed + Self.timelineEpsilon
    var low = 0
    var high = lines.count - 1
    var result: Int?
    while low <= high {
      let mid = low + (high - low) / 2
      if lines[mid].timestamp <= target {
        result = mid
        low = mid + 1
      } else {
        high = mid - 1
      }
    }
    return result
  }

  /// Returns the first index `j` with `lines[j].timestamp > elapsed + Self.timelineEpsilon`,
  /// ensuring duplicate timestamps never produce a zero-second sleep loop.
  func nextLineIndex(after elapsed: TimeInterval) -> Int? {
    guard !lines.isEmpty, elapsed.isFinite else { return nil }
    let target = elapsed + Self.timelineEpsilon
    var low = 0
    var high = lines.count - 1
    var result: Int?
    while low <= high {
      let mid = low + (high - low) / 2
      if lines[mid].timestamp > target {
        result = mid
        high = mid - 1
      } else {
        low = mid + 1
      }
    }
    return result
  }
}

/// Snapshot-in-time evaluation of which lyric line is active and when to wake next.
struct LyricsSchedule: Equatable, Sendable {
  let activeIndex: Int?
  let nextIndex: Int?
  let delayUntilNext: TimeInterval?

  /// Computes the active line, next reachable line, and rate-adjusted sleep delay at `now`.
  static func evaluate(
    lyrics: SyncedLyrics,
    snapshot: PlaybackSnapshot,
    at now: Date
  ) -> LyricsSchedule {
    guard let elapsed = snapshot.elapsed(at: now) else {
      return LyricsSchedule(activeIndex: nil, nextIndex: nil, delayUntilNext: nil)
    }

    let activeIndex = lyrics.activeLineIndex(at: elapsed)
    let rawNextIndex = lyrics.nextLineIndex(after: elapsed)

    let nextIndex: Int?
    if let rawNextIndex {
      if let duration = snapshot.track.duration,
        lyrics.lines[rawNextIndex].timestamp > duration + SyncedLyrics.timelineEpsilon
      {
        nextIndex = nil
      } else {
        nextIndex = rawNextIndex
      }
    } else {
      nextIndex = nil
    }

    let delayUntilNext: TimeInterval?
    if snapshot.isPlaying,
      let nextIndex,
      snapshot.playbackRate.isFinite,
      snapshot.playbackRate > 0
    {
      let delay = (lyrics.lines[nextIndex].timestamp - elapsed) / snapshot.playbackRate
      delayUntilNext = delay.isFinite && delay > 0 ? delay : nil
    } else {
      delayUntilNext = nil
    }

    return LyricsSchedule(
      activeIndex: activeIndex,
      nextIndex: nextIndex,
      delayUntilNext: delayUntilNext
    )
  }
}
