import Foundation
import Testing

@testable import PluginMediaCore

struct PlaybackSnapshotTests {
  private let start = Date(timeIntervalSinceReferenceDate: 1000)
  private let source = MediaSource.ID("test")
  private let song = MediaTrack(id: "1", title: "Song", artist: "Band", duration: 200)

  private func snapshot(
    track: MediaTrack? = nil,
    isPlaying: Bool = true,
    rate: Double = 1,
    elapsed: TimeInterval? = 50
  ) -> PlaybackSnapshot {
    PlaybackSnapshot(
      source: source, track: track ?? song, isPlaying: isPlaying, playbackRate: rate,
      elapsed: elapsed, at: start)
  }

  // MARK: Interpolation

  @Test func positionAdvancesWithTimeWhilePlaying() {
    let playing = snapshot()
    #expect(playing.elapsed(at: start) == 50)
    #expect(playing.elapsed(at: start + 30) == 80)
    #expect(playing.remaining(at: start + 30) == 120)
    #expect(playing.playbackInterval == (start - 50)...(start + 150))
  }

  @Test func positionStandsStillWhilePaused() {
    let paused = snapshot(isPlaying: false)
    #expect(paused.elapsed(at: start + 3600) == 50)
    #expect(paused.playbackInterval == nil)
    #expect(paused.startDate == nil)
  }

  @Test func positionStaysWithinTrack() {
    #expect(snapshot().elapsed(at: start + 3600) == 200)
    #expect(snapshot().remaining(at: start + 3600) == 0)
    #expect(snapshot().elapsed(at: start - 3600) == 0)
    #expect(snapshot(elapsed: 999).elapsedAtReferenceDate == 200)
    #expect(snapshot(elapsed: -1).elapsedAtReferenceDate == 0)
  }

  @Test func playbackRateScalesProgress() {
    let fast = snapshot(rate: 2)
    #expect(fast.elapsed(at: start + 30) == 110)
    #expect(fast.playbackInterval == (start - 25)...(start + 75))
  }

  @Test(arguments: [0, -1, Double.nan, Double.infinity])
  func invalidRateFallsBackToNormalSpeed(rate: Double) {
    #expect(snapshot(rate: rate).playbackRate == 1)
  }

  @Test(arguments: [0, -5, Double.nan, Double.infinity])
  func invalidDurationIsUnknown(duration: Double) {
    let stream = snapshot(track: MediaTrack(title: "Radio", duration: duration))
    #expect(stream.track.duration == nil)
    #expect(stream.remaining(at: start) == nil)
    #expect(stream.elapsed(at: start + 1000) == 1050)
    #expect(stream.playbackInterval == nil)
    #expect(stream.startDate == start - 50)
  }

  @Test func unknownPositionStaysUnknown() {
    let unknown = snapshot(elapsed: nil)
    #expect(unknown.elapsed(at: start + 10) == nil)
    #expect(unknown.remaining(at: start + 10) == nil)
    #expect(unknown.playbackInterval == nil)
  }

  @Test func pausingAndResumingKeepsPosition() {
    var snapshot = snapshot()
    snapshot.setPlaying(false, at: start + 10)
    #expect(snapshot.elapsed(at: start + 100) == 60)
    snapshot.setPlaying(true, at: start + 100)
    #expect(snapshot.elapsed(at: start + 105) == 65)
    snapshot.seek(to: 10, at: start + 105)
    #expect(snapshot.elapsed(at: start + 110) == 15)
  }

  // MARK: Merging readings

  private func merge(
    _ reading: PlayerReading,
    into previous: PlaybackSnapshot?,
    after interval: TimeInterval = 0
  ) -> PlaybackSnapshot? {
    PlaybackSnapshot(reading, previous: previous, source: source, at: start + interval)
  }

  @Test func stoppedOrUnknownTrackMeansNothingIsLoaded() {
    #expect(merge(PlayerReading(state: .stopped, track: song), into: snapshot()) == nil)
    #expect(merge(PlayerReading(state: .playing), into: nil) == nil)
  }

  @Test func joiningInTheMiddleLeavesPositionUnknown() throws {
    let joined = try #require(merge(PlayerReading(state: .playing, track: song), into: nil))
    #expect(joined.elapsedAtReferenceDate == nil)
  }

  @Test func followingTrackStartsAtZeroWithoutOldArtwork() throws {
    let next = MediaTrack(id: "2", title: "Next", duration: 100)
    let previous = PlaybackSnapshot(
      source: source, track: song, artwork: .onDemand, isPlaying: true, elapsed: 199, at: start)
    let merged = try #require(
      merge(PlayerReading(state: .playing, track: next), into: previous, after: 1))
    #expect(merged.elapsed(at: start + 1) == 0)
    #expect(merged.artwork == nil)
  }

  @Test func sameTrackKeepsWhatReadingOmits() throws {
    let previous = PlaybackSnapshot(
      source: source, track: song, artwork: .onDemand, isPlaying: true, elapsed: 50, at: start)
    let withoutDuration = MediaTrack(id: "1", title: "Song", artist: "Band")
    let paused = try #require(
      merge(PlayerReading(state: .paused, track: withoutDuration), into: previous, after: 10))
    #expect(paused.track.duration == 200)
    #expect(paused.artwork == .onDemand)
    #expect(!paused.isPlaying)
    #expect(paused.elapsed(at: start + 999) == 60)
  }

  @Test func smallDriftIsIgnoredAndSeekIsNot() throws {
    let previous = snapshot()
    #expect(
      merge(PlayerReading(state: .playing, track: song, elapsed: 60.3), into: previous, after: 10)
        == previous)
    let sought = try #require(
      merge(PlayerReading(state: .playing, track: song, elapsed: 120), into: previous, after: 10))
    #expect(sought.elapsed(at: start + 20) == 130)
  }

  @Test func extremeDurationAndRateDoNotTrap() {
    let huge = MediaTrack(id: "huge", title: "Huge", duration: .greatestFiniteMagnitude)
    let extreme = snapshot(track: huge, rate: .leastNonzeroMagnitude, elapsed: 10)
    #expect(extreme.startDate == nil)
    #expect(extreme.playbackInterval == nil)
  }

  @Test func mergingSameTrackPreservesRateAndClampsReportedElapsed() throws {
    let fast = snapshot(rate: 2, elapsed: 199)
    let atEnd = try #require(
      merge(PlayerReading(state: .playing, track: song, elapsed: 202), into: fast, after: 1))
    #expect(atEnd.playbackRate == 2)
    #expect(atEnd == fast)

    let nanElapsed = try #require(
      merge(PlayerReading(state: .playing, track: song, elapsed: .nan), into: fast, after: 1))
    #expect(nanElapsed == fast)
  }
}
