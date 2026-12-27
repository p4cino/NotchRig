import Foundation
import NotchPluginSDK
import Testing

@testable import NotchPluginSDK
@testable import PluginTeleprompter

/// The model with a manual clock, a recording host and a fake panel. 1,000 points to scroll at
/// 100 points per second take 10 seconds.
@MainActor
struct TeleprompterModelTests {
  private let clock = TeleprompterTestClock()
  private let host = TeleprompterRecordingHost()
  private let preferencesStore = InMemoryStore()
  private let scripts = TeleprompterMemoryStore()
  private let panel = TeleprompterFakePanel()
  private let context: PluginContext
  private let model: TeleprompterModel

  init() {
    context = PluginContext(
      manifest: TeleprompterPlugin.manifest, host: host, store: preferencesStore)
    model = TeleprompterModel(
      context: context, clock: clock.clock, store: scripts, panel: panel)
    model.setSpeed(100)
  }

  /// The notch is open on the Teleprompter tab and its surface measured the script.
  private func showNotch(content: Double = 1200, viewport: Double = 200) {
    model.notchViewAppeared()
    model.updateLayout(contentHeight: content, viewportHeight: viewport, on: .notch)
  }

  private func progress() -> Double { model.playback.progress(at: clock.uptime) }

  // MARK: Rest

  @Test func startIsIdle() async {
    #expect(!model.isPlaying)
    #expect(!model.isRunning)
    #expect(model.scriptText == "A script")
    #expect(clock.sleeperCount == 0)
    #expect(context.runningTaskCount == 0)
    #expect(!panel.isShown)
    #expect(
      Set(host.commands.map(\.key)) == [
        "teleprompter.toggle", "teleprompter.restart", "teleprompter.panel",
      ])
  }

  @Test func playingWithNothingOnScreenScrollsNothing() async {
    model.play()
    #expect(model.isPlaying)
    #expect(!model.isRunning)
    await settle()
    #expect(clock.sleeperCount == 0)
    #expect(context.runningTaskCount == 0)
  }

  @Test func theNoticeOfAnUnreadableScriptIsKept() {
    let broken = TeleprompterMemoryStore(text: "", notice: "Could not read")
    let model = TeleprompterModel(
      context: context, clock: clock.clock, store: broken, panel: panel)
    #expect(model.notice == "Could not read")
    #expect(!model.hasScript)
  }

  // MARK: Playing

  @Test func playingOnScreenArmsExactlyOneWakeAtTheEnd() async {
    showNotch()
    model.play()
    await settle()
    #expect(model.isRunning)
    #expect(clock.sleeperCount == 1)
    #expect(context.runningTaskCount == 1)
    #expect(clock.nextWake == 10)

    await clock.advance(by: 4)
    #expect(model.offset() == 400)
    #expect(clock.sleeperCount == 1)
  }

  @Test func theEndOfTheScriptStopsPlaybackAndLeavesNothingRunning() async {
    showNotch()
    model.play()
    await clock.advance(by: 10)

    #expect(!model.isPlaying)
    #expect(!model.isRunning)
    #expect(model.offset() == 1000)
    #expect(clock.sleeperCount == 0)
    #expect(context.runningTaskCount == 0)
    #expect(host.command("teleprompter.toggle")?.title == "Play Teleprompter")

    // Playing again starts over.
    model.play()
    #expect(model.offset() == 0)
    await settle()
    #expect(clock.nextWake == 10)
  }

  @Test func pausingStopsTheWakeAtOnceAndALateWakeChangesNothing() async {
    showNotch()
    model.play()
    await clock.advance(by: 3)
    model.pause()
    #expect(!model.isRunning)
    await settle()
    #expect(clock.sleeperCount == 0)
    #expect(context.runningTaskCount == 0)

    await clock.advance(by: 60)
    #expect(model.offset() == 300)
    #expect(!model.isPlaying)
  }

  @Test func aSleepThatEndsEarlySleepsAgainForTheRest() async {
    showNotch()
    model.play()
    await clock.advance(by: 4)
    await clock.wakeEarly()

    #expect(model.isRunning)
    #expect(model.isPlaying)
    await settle()
    #expect(clock.sleeperCount == 1)
    #expect(clock.nextWake == 6)
  }

  @Test func changingTheSpeedMovesTheWake() async {
    showNotch()
    model.play()
    await clock.advance(by: 2)
    model.setSpeed(200)
    await settle()

    #expect(clock.sleeperCount == 1)
    #expect(clock.nextWake == 4)
    #expect(model.offset() == 200)
  }

  @Test func aShortScriptThatFitsNeverScrolls() async {
    showNotch(content: 100, viewport: 200)
    model.play()
    await settle()
    #expect(!model.isRunning)
    #expect(clock.sleeperCount == 0)
  }

  @Test func aNewMeasurementKeepsThePlaceAndMovesTheWake() async {
    showNotch()
    model.play()
    await clock.advance(by: 5)
    model.updateLayout(contentHeight: 2200, viewportHeight: 200, on: .notch)
    await settle()

    #expect(progress() == 0.5)
    #expect(clock.nextWake == 10)
  }

  @Test func layoutNoiseIsIgnored() async {
    showNotch()
    model.play()
    await settle()
    model.updateLayout(contentHeight: 1200.3, viewportHeight: 199.9, on: .notch)
    #expect(model.playback.maxOffset == 1000)
    model.updateLayout(contentHeight: 1201, viewportHeight: 200, on: .notch)
    #expect(model.playback.maxOffset == 1001)
  }

  // MARK: Collapsing

  @Test func collapsingTheNotchStopsTheTextAndTheWake() async {
    showNotch()
    model.play()
    await clock.advance(by: 3)
    model.notchViewDisappeared()
    #expect(!model.isRunning)
    #expect(model.isPlaying)
    await settle()
    #expect(clock.sleeperCount == 0)
    #expect(context.runningTaskCount == 0)

    await clock.advance(by: 60)
    #expect(model.offset() == 300)
  }

  @Test func openingTheNotchAgainContinuesWhereItStopped() async {
    showNotch()
    model.play()
    await clock.advance(by: 3)
    model.notchViewDisappeared()
    await clock.advance(by: 60)

    model.notchViewAppeared()
    await settle()
    #expect(model.isRunning)
    #expect(model.offset() == 300)
    #expect(clock.nextWake == 7)
  }

  @Test func aReplacedViewDoesNotHideTheScript() async {
    showNotch()
    model.notchViewAppeared()  // The new view appears before the old one disappears.
    model.notchViewDisappeared()
    model.play()
    #expect(model.isRunning)

    model.notchViewDisappeared()
    #expect(!model.isRunning)
    // An extra disappear does not make the count negative.
    model.notchViewDisappeared()
    model.notchViewAppeared()
    #expect(model.isRunning)
  }

  // MARK: Hover

  @Test func hoveringPausesAndLeavingContinues() async {
    showNotch()
    model.play()
    await clock.advance(by: 2)
    model.setHovering(true, on: .notch)
    #expect(model.isPausedByHover)
    #expect(!model.isRunning)
    await settle()
    #expect(clock.sleeperCount == 0)

    await clock.advance(by: 30)
    #expect(model.offset() == 200)
    model.setHovering(false, on: .notch)
    await settle()
    #expect(model.isRunning)
    #expect(!model.isPausedByHover)
    #expect(clock.nextWake == 8)
  }

  @Test func aViewThatDisappearsWhileHoveredDoesNotLeaveTheScriptHeld() async {
    showNotch()
    model.play()
    model.setHovering(true, on: .notch)
    #expect(!model.isRunning)

    // SwiftUI does not always say that the pointer left a view that is removed.
    model.notchViewDisappeared()
    model.notchViewAppeared()
    await settle()
    #expect(model.isRunning)
    #expect(!model.isPausedByHover)
  }

  @Test func hoverDoesNothingWhenTheUserTurnedItOff() async {
    showNotch()
    model.setPausesOnHover(false)
    model.play()
    model.setHovering(true, on: .notch)
    #expect(model.isRunning)
    #expect(!model.isPausedByHover)

    // Turning it on while the pointer is there pauses at once.
    model.setPausesOnHover(true)
    #expect(!model.isRunning)
  }

  // MARK: Script

  @Test func savingAScriptStartsItOverStopped() async {
    showNotch()
    model.play()
    await clock.advance(by: 3)

    #expect(model.saveScript("New script") == nil)
    #expect(scripts.saved == ["New script"])
    #expect(model.scriptText == "New script")
    #expect(model.notice == nil)
    #expect(!model.isPlaying)
    #expect(model.offset() == 0)
    await settle()
    #expect(clock.sleeperCount == 0)
  }

  @Test func aScriptThatCannotBeSavedChangesNothing() async {
    showNotch()
    model.play()
    await clock.advance(by: 3)
    scripts.saveFailure = .tooLarge

    #expect(model.saveScript("Too big") == .tooLarge)
    #expect(model.scriptText == "A script")
    #expect(model.isPlaying)
    #expect(model.offset() == 300)
  }

  @Test func aBlankScriptHasNothingToScroll() async {
    showNotch()
    #expect(model.saveScript("  \n\t ") == nil)
    #expect(!model.hasScript)
    model.play()
    await settle()
    #expect(!model.isRunning)
    #expect(clock.sleeperCount == 0)

    // Writing a script again makes the last measurement count again.
    #expect(model.saveScript("Words") == nil)
    model.play()
    await settle()
    #expect(model.isRunning)
  }

  // MARK: Preferences

  @Test func preferencesAreClampedAndSurviveARestart() {
    model.setFontSize(500)
    model.setOpacity(0)
    model.setMirrored(true)
    model.setPausesOnHover(false)
    #expect(model.preferences.fontSize == TeleprompterLimits.fontSizeRange.upperBound)
    #expect(model.preferences.opacity == TeleprompterLimits.opacityRange.lowerBound)

    let again = TeleprompterModel(
      context: context, clock: clock.clock, store: scripts, panel: panel)
    #expect(again.preferences == model.preferences)
    #expect(again.preferences.speed == 100)
    #expect(again.preferences.isMirrored)
    #expect(!again.preferences.pausesOnHover)
  }

  @Test func theFontStepStaysInsideItsBounds() {
    for _ in 0..<100 { model.adjustFontSize(by: -TeleprompterLimits.fontSizeStep) }
    #expect(model.preferences.fontSize == TeleprompterLimits.fontSizeRange.lowerBound)
    for _ in 0..<100 { model.adjustFontSize(by: TeleprompterLimits.fontSizeStep) }
    #expect(model.preferences.fontSize == TeleprompterLimits.fontSizeRange.upperBound)
  }

  // MARK: The panel under the camera

  @Test func theNotchSurfaceStepsAsideWhileThePanelShowsTheScript() async {
    showNotch()
    model.play()
    await clock.advance(by: 5)

    model.showPanel()
    #expect(panel.isShown)
    #expect(model.activeSurface == .panel)
    #expect(model.isPanelOpen)
    // Nothing is measured on the new surface yet, so nothing scrolls.
    #expect(!model.isRunning)

    // The notch no longer reports anything.
    model.updateLayout(contentHeight: 5000, viewportHeight: 10, on: .notch)
    model.setHovering(true, on: .notch)
    #expect(!model.isRunning)
    #expect(!model.isPausedByHover)

    model.updateLayout(contentHeight: 700, viewportHeight: 200, on: .panel)
    await settle()
    #expect(model.isRunning)
    // The place on the script survived the change of surface.
    #expect(progress() == 0.5)
    #expect(clock.sleeperCount == 1)
  }

  @Test func thePanelKeepsScrollingWhileTheNotchIsCollapsed() async {
    model.showPanel()
    model.updateLayout(contentHeight: 1200, viewportHeight: 200, on: .panel)
    model.play()
    await settle()
    #expect(model.isRunning)

    model.notchViewAppeared()
    model.notchViewDisappeared()
    #expect(model.isRunning)
  }

  @Test func closingThePanelStopsItsWakeAndHidesIt() async {
    model.showPanel()
    model.updateLayout(contentHeight: 1200, viewportHeight: 200, on: .panel)
    model.play()
    await settle()
    #expect(clock.sleeperCount == 1)

    model.hidePanel()
    #expect(!panel.isShown)
    #expect(model.activeSurface == .notch)
    #expect(!model.isRunning)
    await settle()
    #expect(clock.sleeperCount == 0)
  }

  @Test func aPanelThatCannotBeShownLeavesTheNotchShowingTheScript() async {
    showNotch()
    model.play()
    panel.canShow = false
    model.showPanel()

    #expect(!model.isPanelOpen)
    #expect(model.activeSurface == .notch)
    #expect(host.command("teleprompter.panel")?.title == "Show Teleprompter Under Camera")
    // The notch has to measure again, because the change of surface cleared the measurement.
    model.updateLayout(contentHeight: 1200, viewportHeight: 200, on: .notch)
    await settle()
    #expect(model.isRunning)
  }

  @Test func theSecondTimeThePanelOpensItMeasuresAgain() async {
    model.showPanel()
    model.updateLayout(contentHeight: 1200, viewportHeight: 200, on: .panel)
    model.play()
    await clock.advance(by: 5)
    model.hidePanel()
    model.showPanel()
    #expect(!model.isRunning)

    model.updateLayout(contentHeight: 1200, viewportHeight: 200, on: .panel)
    await settle()
    #expect(model.isRunning)
    #expect(progress() == 0.5)
  }

  @Test func showingThePanelTwiceOrHidingItWhenClosedDoesNothing() {
    model.hidePanel()
    #expect(panel.hideCount == 0)
    model.showPanel()
    model.showPanel()
    #expect(panel.showCount == 1)
    model.togglePanel()
    #expect(!panel.isShown)
    #expect(panel.hideCount == 1)
  }

  // MARK: Commands

  @Test func theCommandsDriveThePlayback() async {
    showNotch()
    host.command("teleprompter.toggle")?.perform()
    #expect(model.isPlaying)
    #expect(host.command("teleprompter.toggle")?.title == "Pause Teleprompter")

    await clock.advance(by: 2)
    host.command("teleprompter.restart")?.perform()
    #expect(model.offset() == 0)
    #expect(model.isPlaying)

    host.command("teleprompter.panel")?.perform()
    #expect(model.isPanelOpen)
    #expect(host.command("teleprompter.panel")?.title == "Hide Teleprompter Under Camera")
    host.command("teleprompter.panel")?.perform()
    #expect(!model.isPanelOpen)
  }

  // MARK: Stopping

  @Test func stopEndsEverythingAtOnce() async {
    showNotch()
    model.play()
    model.showPanel()
    model.updateLayout(contentHeight: 1200, viewportHeight: 200, on: .panel)
    await settle()
    #expect(clock.sleeperCount == 1)
    let commands = host.commands

    model.stop()
    #expect(model.isStopped)
    #expect(!model.isRunning)
    #expect(!panel.isShown)
    #expect(host.commands.isEmpty)

    await settle()
    #expect(clock.sleeperCount == 0)
    #expect(context.runningTaskCount == 0)

    // A late wake, a view that is still on screen and a command that was already handed out do
    // nothing.
    await clock.advance(by: 60)
    model.play()
    model.showPanel()
    model.notchViewAppeared()
    model.setHovering(true, on: .notch)
    commands.first { $0.key == "teleprompter.toggle" }?.perform()
    commands.first { $0.key == "teleprompter.panel" }?.perform()
    model.setSpeed(150)
    #expect(model.saveScript("x") == .writeFailed)
    await settle()
    #expect(!model.isPlaying)
    #expect(!model.isPanelOpen)
    #expect(panel.showCount == 1)
    #expect(clock.sleeperCount == 0)
    #expect(host.commands.isEmpty)
    #expect(model.preferences.speed == 100)
  }

  @Test func stopTwiceIsHarmless() {
    model.showPanel()
    model.stop()
    model.stop()
    #expect(panel.hideCount == 1)
  }

  @Test func aDisabledContextDoesNotStartAnything() async {
    showNotch()
    context.invalidate()
    model.play()
    model.showPanel()
    await settle()
    #expect(!model.isPlaying)
    #expect(!panel.isShown)
    #expect(clock.sleeperCount == 0)
  }
}
