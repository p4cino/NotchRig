import Foundation
import Testing

@testable import PluginTeleprompter

/// The state machine with plain numbers for the time: 1,000 points to scroll at 100 points per
/// second take 10 seconds.
struct TeleprompterPlaybackTests {
  private func machine(speed: Double = 100, content: Double = 1200, viewport: Double = 200)
    -> TeleprompterPlayback
  {
    var playback = TeleprompterPlayback(speed: speed)
    playback.setMetrics(contentHeight: content, viewportHeight: viewport, at: 0)
    return playback
  }

  @Test func startsStoppedAtTheTop() {
    let playback = machine()
    #expect(!playback.isPlaying)
    #expect(!playback.isRunning)
    #expect(playback.offset(at: 50) == 0)
    #expect(playback.timeUntilEnd(at: 50) == nil)
  }

  @Test func scrollsAtTheSpeedInPointsPerSecond() {
    var playback = machine()
    playback.play(at: 10)
    #expect(playback.isRunning)
    #expect(playback.offset(at: 10) == 0)
    #expect(playback.offset(at: 12) == 200)
    #expect(playback.progress(at: 15) == 0.5)
    #expect(playback.timeUntilEnd(at: 12) == 8)
  }

  @Test func pauseKeepsThePositionAndPlayContinuesFromIt() {
    var playback = machine()
    playback.play(at: 0)
    playback.pause(at: 3)
    #expect(playback.offset(at: 3) == 300)
    #expect(playback.offset(at: 99) == 300)
    #expect(!playback.isRunning)

    playback.play(at: 100)
    #expect(playback.offset(at: 102) == 500)
  }

  @Test func toggleSwitchesBetweenPlayAndPause() {
    var playback = machine()
    playback.toggle(at: 0)
    #expect(playback.isPlaying)
    playback.toggle(at: 1)
    #expect(!playback.isPlaying)
    #expect(playback.offset(at: 1) == 100)
  }

  @Test func changingTheSpeedKeepsThePositionAndChangesTheRateFromNow() {
    var playback = machine()
    playback.play(at: 0)
    playback.setSpeed(200, at: 2)
    #expect(playback.offset(at: 2) == 200)
    #expect(playback.offset(at: 3) == 400)
    #expect(playback.timeUntilEnd(at: 3) == 3)
  }

  @Test func speedIsClampedAndNotFiniteFallsBackToTheDefault() {
    var playback = machine()
    playback.setSpeed(10_000, at: 0)
    #expect(playback.speed == TeleprompterLimits.speedRange.upperBound)
    playback.setSpeed(-5, at: 0)
    #expect(playback.speed == TeleprompterLimits.speedRange.lowerBound)
    playback.setSpeed(.nan, at: 0)
    #expect(playback.speed == TeleprompterLimits.defaultSpeed)
    playback.setSpeed(.infinity, at: 0)
    #expect(playback.speed == TeleprompterLimits.defaultSpeed)
  }

  @Test func aHoldStopsTheTextAndReleasingItContinuesWithoutALeap() {
    var playback = machine()
    playback.play(at: 0)
    playback.setHeld(true, at: 4)
    #expect(playback.isPlaying)
    #expect(!playback.isRunning)
    #expect(playback.offset(at: 60) == 400)

    playback.setHeld(false, at: 60)
    #expect(playback.isRunning)
    #expect(playback.offset(at: 61) == 500)
  }

  @Test func reachingTheEndStopsPlaybackAtTheEnd() {
    var playback = machine()
    playback.play(at: 0)
    #expect(playback.offset(at: 10) == 1000)
    #expect(playback.offset(at: 500) == 1000)

    playback.sync(at: 500)
    #expect(!playback.isPlaying)
    #expect(!playback.isRunning)
    #expect(playback.timeUntilEnd(at: 500) == nil)
  }

  @Test func playingAtTheEndStartsOver() {
    var playback = machine()
    playback.play(at: 0)
    playback.sync(at: 20)
    playback.play(at: 30)
    #expect(playback.offset(at: 30) == 0)
    #expect(playback.offset(at: 31) == 100)
  }

  @Test func restartGoesBackToTheTopAndKeepsTheUsersWish() {
    var playback = machine()
    playback.play(at: 0)
    playback.restart(at: 4)
    #expect(playback.isPlaying)
    #expect(playback.offset(at: 4) == 0)
    #expect(playback.offset(at: 5) == 100)

    playback.pause(at: 5)
    playback.restart(at: 6)
    #expect(!playback.isPlaying)
    #expect(playback.offset(at: 7) == 0)
  }

  @Test func aNewMeasurementKeepsTheReadingPlaceAsAFraction() {
    var playback = machine()
    playback.play(at: 0)
    // Halfway, then the text gets longer (a larger font): the place on the script stays.
    playback.setMetrics(contentHeight: 2200, viewportHeight: 200, at: 5)
    #expect(playback.progress(at: 5) == 0.5)
    #expect(playback.offset(at: 5) == 1000)
    // The speed is in points, so the rest takes longer: 1,000 points at 100 per second.
    #expect(playback.timeUntilEnd(at: 5) == 10)
  }

  @Test func aNewMeasurementFirstBringsThePositionUpToDateWithTheOldOne() {
    var playback = machine()
    playback.play(at: 0)
    // Two seconds ran with the old measurement (200 of 1,000 points) before the change.
    playback.setMetrics(contentHeight: 2200, viewportHeight: 200, at: 2)
    #expect(playback.progress(at: 2) == 0.2)
  }

  @Test func nothingScrollsWhenTheScriptFitsTheViewport() {
    var playback = machine(content: 100, viewport: 200)
    playback.play(at: 0)
    #expect(playback.isPlaying)
    #expect(!playback.isRunning)
    #expect(playback.offset(at: 50) == 0)
    #expect(playback.timeUntilEnd(at: 50) == nil)
  }

  @Test func losingAndRegainingTheMeasurementKeepsThePlace() {
    var playback = machine()
    playback.play(at: 0)
    playback.setMetrics(contentHeight: 0, viewportHeight: 0, at: 5)
    #expect(!playback.isRunning)
    playback.setMetrics(contentHeight: 1200, viewportHeight: 200, at: 9)
    #expect(playback.progress(at: 9) == 0.5)
    #expect(playback.isRunning)
  }

  @Test func invalidMeasurementsCountAsNothing() {
    var playback = machine()
    playback.setMetrics(contentHeight: .nan, viewportHeight: 200, at: 0)
    #expect(playback.maxOffset == 0)
    playback.setMetrics(contentHeight: -5, viewportHeight: -1, at: 0)
    #expect(playback.maxOffset == 0)
    playback.setMetrics(contentHeight: .infinity, viewportHeight: 200, at: 0)
    #expect(playback.maxOffset == 0)
  }

  @Test func theClockGoingBackwardsNeverMovesTheTextBackwards() {
    var playback = machine()
    playback.play(at: 100)
    #expect(playback.offset(at: 90) == 0)
    playback.pause(at: 80)
    #expect(playback.offset(at: 80) == 0)
  }

  @Test func seekClampsAndIgnoresNotFiniteValues() {
    var playback = machine()
    playback.seek(toProgress: 0.25, at: 0)
    #expect(playback.offset(at: 0) == 250)
    playback.seek(toProgress: 7, at: 0)
    #expect(playback.progress(at: 0) == 1)
    playback.seek(toProgress: -1, at: 0)
    #expect(playback.progress(at: 0) == 0)
    playback.seek(toProgress: .nan, at: 0)
    #expect(playback.progress(at: 0) == 0)
  }

  @Test func theEndIsExactEvenWithAwkwardNumbers() throws {
    var playback = machine(speed: 37, content: 1000.3, viewport: 333.1)
    playback.play(at: 0)
    let wait = try #require(playback.timeUntilEnd(at: 0))
    #expect(playback.progress(at: wait) == 1)
  }
}
