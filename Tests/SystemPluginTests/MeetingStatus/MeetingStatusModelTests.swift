import Foundation
import NotchCore
import NotchPluginSDK
import NotchTestSupport
import Testing

@testable import PluginMeetingStatus

@MainActor
struct MeetingStatusModelTests {
  private let host = MeetingStatusFakeHost()
  private let source = MeetingStatusFakeSource()
  private let clock = MeetingStatusFakeClock()
  private let store = InMemoryStore()
  private let key = MeetingStatusModel.activityKey

  private func makeContext() -> PluginContext {
    PluginContext(manifest: MeetingStatusPlugin.manifest, host: host, store: store)
  }

  /// Holds every model of a test, so that none is released before the test ends.
  private final class Retained {
    var models: [MeetingStatusModel] = []
  }
  private let retained = Retained()

  private func makeModel(_ context: PluginContext? = nil) -> MeetingStatusModel {
    let model = MeetingStatusModel(
      context: context ?? makeContext(), source: source, clock: clock.clock)
    retained.models.append(model)
    return model
  }

  // MARK: Manifest

  @Test func manifestIsDisabledByDefaultAndNeedsNoPermission() {
    let manifest = MeetingStatusPlugin.manifest
    #expect(manifest.id == PluginID("dev.notchrig.meeting-status"))
    #expect(!manifest.isEnabledByDefault)
    #expect(manifest.tabGroup == .calls)
    #expect(manifest.permissions.isEmpty)
    #expect(manifest.category == .communication)
    #expect(manifest.shortName.count <= 6)
  }

  @Test func requestingMicrophoneOrCameraAccessIsRefused() async {
    let context = makeContext()
    var prompted = false
    await #expect(throws: PluginContextError.undeclaredPermission(.microphone)) {
      try await context.requestAccess(to: .microphone) {
        prompted = true
        return true
      }
    }
    await #expect(throws: PluginContextError.undeclaredPermission(.camera)) {
      try await context.requestAccess(to: .camera) {
        prompted = true
        return true
      }
    }
    #expect(!prompted)
  }

  // MARK: Start

  @Test func startingWithNothingInUseDoesNoWorkAndPublishesNothing() {
    let model = makeModel()
    #expect(source.observeCount == 1)
    #expect(clock.sleeperCount == 0)
    #expect(host.publishCount == 0)
    #expect(!model.isInCall)
  }

  @Test func startingWhileAMicrophoneIsAlreadyInUseCountsFromNowAndConfirmsAfterTheDelay() async {
    source.snapshot = MeetingSignalSnapshot(
      isMicrophoneInUse: true, isCameraInUse: false, appName: nil)
    let model = makeModel()
    #expect(!model.isInCall)
    #expect(host.activities[key] == nil)
    await clock.advance(by: 3)
    #expect(model.isInCall)
    #expect(host.activities[key] != nil)
  }

  // MARK: Debounce and Live Activity

  @Test func shortBlipNeverShowsAnActivityAndLeavesNoTimerBehind() async {
    _ = makeModel()
    source.set(microphone: true)
    await settle()
    #expect(clock.sleeperCount == 1)
    await clock.advance(by: 1)
    source.set(microphone: false)
    await settle()
    #expect(clock.sleeperCount == 0)
    await clock.advance(by: 30)
    #expect(host.publishCount == 0)
    #expect(host.activities.isEmpty)
  }

  @Test func holdingTheMicrophoneShowsAnElapsedActivityFromTheFirstSignal() async {
    let model = makeModel()
    let began = clock.now
    source.set(microphone: true, app: "Zoom")
    await clock.advance(by: 3)

    #expect(model.isInCall)
    #expect(model.callStartedAt == began)
    let activity = host.activities[key]
    #expect(activity?.title == "In a call · Zoom")
    #expect(activity?.content == .elapsed(since: began))
    #expect(activity?.relevantContexts == [.meeting])
    #expect(activity?.priority == .standard)
    #expect(activity?.systemImage == "mic.fill")
    #expect(activity?.action == nil)
    // A call in progress has no pending deadline: nothing sleeps and nothing ticks.
    #expect(clock.sleeperCount == 0)
  }

  @Test func appNameIsGenericWhenPublicAPICannotTellWhichAppHoldsTheMicrophone() async {
    _ = makeModel()
    source.set(microphone: true, app: nil)
    await clock.advance(by: 3)
    #expect(host.activities[key]?.title == "In a call")
  }

  @Test func appNameAppearingLaterUpdatesTheSameActivityOnce() async {
    _ = makeModel()
    source.set(microphone: true)
    await clock.advance(by: 3)
    let published = host.publishCount
    source.set(microphone: true, app: "Teams")
    #expect(host.activities[key]?.title == "In a call · Teams")
    #expect(host.publishCount == published + 1)
    // The same reading again does not republish.
    source.set(microphone: true, app: "Teams")
    #expect(host.publishCount == published + 1)
  }

  @Test func cameraAloneIsACallAndUsesTheCameraSymbol() async {
    let model = makeModel()
    source.set(camera: true)
    await clock.advance(by: 3)
    #expect(model.isInCall)
    #expect(host.activities[key]?.systemImage == "video.fill")
  }

  @Test func theAppNameIsKeptWhenOnlyTheCameraRemains() async {
    _ = makeModel()
    source.set(microphone: true, camera: true, app: "Meet")
    await clock.advance(by: 3)
    source.set(camera: true)
    #expect(host.activities[key]?.title == "In a call · Meet")
  }

  @Test func shortGapInTheMiddleOfACallKeepsItAndDoesNotRepublish() async {
    _ = makeModel()
    source.set(microphone: true, app: "Zoom")
    await clock.advance(by: 3)
    let published = host.publishCount
    source.set(microphone: false)
    await settle()
    #expect(clock.sleeperCount == 1)
    await clock.advance(by: 5)
    #expect(host.activities[key] != nil)
    source.set(microphone: true, app: "Zoom")
    #expect(host.publishCount == published)
    await settle()
    #expect(clock.sleeperCount == 0)
    #expect(host.endCount == 0)
  }

  @Test func theCallEndsAfterTheGraceAndTheActivityGoesAway() async {
    let model = makeModel()
    source.set(microphone: true, app: "Zoom")
    await clock.advance(by: 20 * 60)
    source.set(microphone: false)
    await clock.advance(by: 8)
    #expect(!model.isInCall)
    #expect(host.activities.isEmpty)
    #expect(model.callAppName == nil)
    #expect(clock.sleeperCount == 0)
    // 20 minutes of the call count; the grace period does not.
    #expect(model.weekDays().last?.minutes == 20)
  }

  @Test func aCallWhoseEndWasNotAnnouncedEndsOnTheNextReading() async {
    let model = makeModel()
    source.set(microphone: true)
    await clock.advance(by: 3)
    #expect(model.isInCall)
    // The hardware goes quiet without any callback. The next reading, whenever it comes, starts
    // the grace period.
    source.snapshot = .idle
    model.refresh()
    await clock.advance(by: 8)
    #expect(!model.isInCall)
    #expect(host.activities.isEmpty)
  }

  // MARK: Minutes

  @Test func twoCallsAddUpAndNothingIsRecordedByDefault() async {
    let model = makeModel()
    for minutes in [30, 15] {
      source.set(microphone: true)
      await clock.advance(by: TimeInterval(minutes * 60))
      source.set(microphone: false)
      await clock.advance(by: 60)
    }
    #expect(model.weekTotalMinutes() == 45)
    #expect(store.data(forKey: "plugin.dev.notchrig.meeting-status.dailyTotals") == nil)
    #expect(!model.persistsDailyTotals)
  }

  @Test func theWindowForgetsOldDays() async {
    let model = makeModel()
    source.set(microphone: true)
    await clock.advance(by: 600)
    source.set(microphone: false)
    await clock.advance(by: 60)
    #expect(model.weekTotalMinutes() == 10)
    await clock.advance(by: 7 * 86_400)
    #expect(model.weekTotalMinutes() == 0)
  }

  // MARK: Opt-in persistence

  @Test func optingInStoresOnlyDayTotalsAndTheyComeBackAfterARestart() async throws {
    let context = makeContext()
    let model = makeModel(context)
    model.setPersistsDailyTotals(true)
    source.set(microphone: true, app: "Zoom")
    await clock.advance(by: 25 * 60)
    source.set(microphone: false)
    await clock.advance(by: 8)
    model.shutDown()

    let raw = try #require(store.data(forKey: "plugin.dev.notchrig.meeting-status.dailyTotals"))
    let stored = try JSONDecoder().decode([String: Int].self, from: raw)
    #expect(stored == ["2026-12-28": 25 * 60])
    let text = String(decoding: raw, as: UTF8.self)
    #expect(!text.contains("Zoom"))

    let restarted = MeetingStatusModel(
      context: makeContext(), source: MeetingStatusFakeSource(), clock: clock.clock)
    #expect(restarted.persistsDailyTotals)
    #expect(restarted.weekTotalMinutes() == 25)
  }

  @Test func withoutOptInATotalLeftInTheStoreIsIgnored() {
    let seed = makeContext()
    try? seed.setPreference(["2026-12-28": 3600], forKey: MeetingStatusModel.totalsPreferenceKey)
    let model = makeModel()
    #expect(model.weekTotalMinutes() == 0)
  }

  @Test func optingOutDeletesWhatWasStored() async throws {
    let model = makeModel()
    model.setPersistsDailyTotals(true)
    source.set(microphone: true)
    await clock.advance(by: 600)
    source.set(microphone: false)
    await clock.advance(by: 8)
    #expect(store.data(forKey: "plugin.dev.notchrig.meeting-status.dailyTotals") != nil)

    model.setPersistsDailyTotals(false)
    let remaining = makeContext().preference(
      [String: Int].self, forKey: MeetingStatusModel.totalsPreferenceKey)
    #expect(remaining == nil)
    // Nothing but an empty marker is left behind, not a single day.
    let raw = store.data(forKey: "plugin.dev.notchrig.meeting-status.dailyTotals")
    #expect(raw == nil || String(decoding: raw ?? Data(), as: UTF8.self) == "null")
    #expect(!model.persistsDailyTotals)
    // The minutes stay in memory for this session.
    #expect(model.weekTotalMinutes() == 10)
  }

  // MARK: Sleep, icon, name

  @Test func sleepEndsTheCallAtOnceAndTheTimeAsleepIsNotCounted() async {
    let model = makeModel()
    source.set(microphone: true, app: "Zoom")
    await clock.advance(by: 10 * 60)
    #expect(model.isInCall)

    source.sleep()
    #expect(!model.isInCall)
    #expect(host.activities.isEmpty)
    #expect(model.weekDays().last?.minutes == 10)

    // The Mac is asleep for hours; on wake the microphone is idle and nothing was added.
    await clock.advance(by: 6 * 3600)
    source.set(microphone: false)
    source.wake()
    await clock.advance(by: 60)
    #expect(model.weekTotalMinutes() == 10)
    #expect(clock.sleeperCount == 0)
  }

  @Test func aCallStillRunningAfterWakeStartsAFreshOne() async {
    let model = makeModel()
    source.set(microphone: true)
    await clock.advance(by: 60)
    source.sleep()
    await clock.advance(by: 3600)
    let wokeAt = clock.now
    source.snapshot = MeetingSignalSnapshot(
      isMicrophoneInUse: true, isCameraInUse: false, appName: "Teams")
    source.wake()
    await clock.advance(by: 3)
    #expect(model.isInCall)
    #expect(model.callStartedAt == wokeAt)
    #expect(host.activities[key]?.title == "In a call · Teams")
  }

  @Test func aHardwareEventJustBeforeSleepDoesNotBringTheCallBackWithTheSleepInIt() async {
    let model = makeModel()
    source.set(microphone: true, app: "Zoom")
    await clock.advance(by: 10 * 60)
    source.sleep()
    // The call app still holds the microphone when its last event arrives, before the Mac is out.
    source.set(microphone: true, app: "Zoom")
    #expect(!model.isInCall)
    #expect(clock.sleeperCount == 0)

    await clock.advance(by: 8 * 3600)
    #expect(!model.isInCall)
    #expect(host.activities.isEmpty)
    #expect(model.weekTotalMinutes() == 10)

    // On wake the microphone is idle: nothing was added and nothing starts.
    source.set(microphone: false)
    source.wake()
    await clock.advance(by: 60)
    #expect(!model.isInCall)
    #expect(model.weekTotalMinutes() == 10)
  }

  @Test func sleepWithoutACallDoesNothing() async {
    let model = makeModel()
    source.sleep()
    #expect(!model.isInCall)
    #expect(host.publishCount == 0)
    #expect(clock.sleeperCount == 0)
  }

  @Test func theVideoIconStaysForTheWholeCallOnceTheCameraWasOn() async {
    _ = makeModel()
    source.set(microphone: true, camera: true, app: "Meet")
    await clock.advance(by: 3)
    source.set(microphone: true)
    #expect(host.activities[key]?.systemImage == "video.fill")
    source.set(microphone: false)
    #expect(host.activities[key]?.systemImage == "video.fill")
  }

  @Test func theNextCallStartsWithoutTheLastOnesIconOrName() async {
    let model = makeModel()
    source.set(microphone: true, camera: true, app: "Meet")
    await clock.advance(by: 3)
    source.set(microphone: false)
    await clock.advance(by: 8)
    #expect(!model.isInCall)

    source.set(microphone: true)
    await clock.advance(by: 3)
    #expect(host.activities[key]?.title == "In a call")
    #expect(host.activities[key]?.systemImage == "mic.fill")
  }

  @Test func theAppSeenWhileTheStartIsDebouncedNamesTheCall() async {
    _ = makeModel()
    source.set(microphone: true, camera: true, app: "Meet")
    await clock.advance(by: 1)
    // The microphone drops before the delay ends; the call that follows is still Meet's.
    source.set(camera: true)
    await clock.advance(by: 2)
    #expect(host.activities[key]?.title == "In a call · Meet")
  }

  @Test func aBlipLeavesNoNameBehindForTheNextCall() async {
    _ = makeModel()
    source.set(microphone: true, app: "Siri")
    await clock.advance(by: 1)
    source.set(microphone: false)
    await clock.advance(by: 10)
    source.set(microphone: true)
    await clock.advance(by: 3)
    #expect(host.activities[key]?.title == "In a call")
  }

  // MARK: More lifecycle and persistence

  @Test func settingsChangesAfterStopAreIgnored() {
    let model = makeModel()
    model.shutDown()
    model.setPersistsDailyTotals(true)
    #expect(!model.persistsDailyTotals)
    #expect(store.data(forKey: "plugin.dev.notchrig.meeting-status.persistDailyTotals") == nil)
  }

  @Test func aCallAcrossMidnightIsSplitBetweenTwoDays() async {
    let model = makeModel()
    clock.setNow(MeetingStatusTime.date(28, 23, 30))
    source.set(microphone: true)
    await clock.advance(by: 3600)
    source.set(microphone: false)
    await clock.advance(by: 8)
    let days = model.weekDays()
    #expect(days[5].minutes == 30)
    #expect(days[6].minutes == 30)
  }

  @Test func storedDaysOutsideTheWindowAreNotKeptWhenSaving() async throws {
    let seed = makeContext()
    try seed.setPreference(true, forKey: MeetingStatusModel.persistPreferenceKey)
    try seed.setPreference(
      ["2026-12-27": 600, "2026-11-01": 900], forKey: MeetingStatusModel.totalsPreferenceKey)
    let model = makeModel()
    #expect(model.weekTotalMinutes() == 10)
    source.set(microphone: true)
    await clock.advance(by: 300)
    source.set(microphone: false)
    await clock.advance(by: 8)
    let stored = makeContext().preference(
      [String: Int].self, forKey: MeetingStatusModel.totalsPreferenceKey)
    #expect(stored == ["2026-12-27": 600, "2026-12-28": 300])
  }

  // MARK: Stop

  @Test func stoppingDuringACallCountsItEndsTheActivityAndReleasesEverything() async {
    let model = makeModel()
    model.setPersistsDailyTotals(true)
    source.set(microphone: true, app: "Zoom")
    await clock.advance(by: 10 * 60)
    #expect(host.activities[key] != nil)

    model.shutDown()
    #expect(host.activities.isEmpty)
    #expect(source.cancelCount == 1)
    #expect(!source.isObserving)
    #expect(clock.sleeperCount == 0)
    #expect(!model.isInCall)
    let stored = makeContext().preference(
      [String: Int].self, forKey: MeetingStatusModel.totalsPreferenceKey)
    #expect(stored == ["2026-12-28": 600])
  }

  @Test func nothingArrivesAfterStop() async {
    let model = makeModel()
    model.shutDown()
    let published = host.publishCount
    source.set(microphone: true, app: "Zoom")
    model.refresh()
    await clock.advance(by: 60)
    #expect(host.publishCount == published)
    #expect(host.activities.isEmpty)
    #expect(clock.sleeperCount == 0)
    // Stopping twice is harmless.
    model.shutDown()
    #expect(source.cancelCount == 1)
  }

  @Test func stoppingWhileADebounceIsPendingCancelsItsTimer() async {
    let model = makeModel()
    source.set(microphone: true)
    await settle()
    #expect(clock.sleeperCount == 1)
    model.shutDown()
    await settle()
    #expect(clock.sleeperCount == 0)
    await clock.advance(by: 60)
    #expect(host.activities.isEmpty)
  }

  // MARK: Plugin and host

  @Test func disabledPluginIsNotInstantiatedAndEnablingStartsItAgain() throws {
    let hub = NotchRig(store: InMemoryStore())
    let id = MeetingStatusPlugin.manifest.id
    let fakeSource = MeetingStatusFakeSource()
    var created = 0
    try hub.plugins.register(MeetingStatusPlugin.self) { [clock] in
      created += 1
      return MeetingStatusPlugin(source: fakeSource, clock: clock.clock)
    }
    hub.plugins.setEnabled(true, for: MeetingStatusPlugin.manifest.id)
    #expect(created == 1)
    #expect(fakeSource.observeCount == 1)

    hub.plugins.setEnabled(false, for: id)
    #expect(hub.plugins.activePlugin(id) == nil)
    #expect(fakeSource.cancelCount == 1)
    #expect(!fakeSource.isObserving)

    hub.plugins.setEnabled(true, for: id)
    #expect(created == 2)
    #expect(fakeSource.observeCount == 2)
  }

  @Test func pluginTheUserDisabledIsNotInstantiatedAtTheNextLaunch() throws {
    let sharedStore = InMemoryStore()
    let id = MeetingStatusPlugin.manifest.id
    let first = NotchRig(store: sharedStore)
    try first.plugins.register(MeetingStatusPlugin.self) { [source, clock] in
      MeetingStatusPlugin(source: source, clock: clock.clock)
    }
    first.plugins.setEnabled(false, for: id)
    let observedBefore = source.observeCount

    let relaunched = NotchRig(store: sharedStore)
    var created = 0
    let secondSource = MeetingStatusFakeSource()
    try relaunched.plugins.register(MeetingStatusPlugin.self) { [clock] in
      created += 1
      return MeetingStatusPlugin(source: secondSource, clock: clock.clock)
    }
    #expect(created == 0)
    #expect(secondSource.observeCount == 0)
    #expect(source.observeCount == observedBefore)
  }

  @Test func otherPartsOfTheAppCanReadTheStateAndNothingElse() async throws {
    let hub = NotchRig(store: InMemoryStore())
    let id = MeetingStatusPlugin.manifest.id
    try hub.plugins.register(MeetingStatusPlugin.self) { [source, clock] in
      MeetingStatusPlugin(source: source, clock: clock.clock)
    }
    hub.plugins.setEnabled(true, for: id)
    let reader = try #require(hub.plugins.activePlugin(id) as? any MeetingStatusProviding)
    #expect(!reader.isInCall)
    #expect(reader.callStartedAt == nil)

    let began = clock.now
    source.set(microphone: true)
    await clock.advance(by: 3)
    #expect(reader.isInCall)
    #expect(reader.callStartedAt == began)
    #expect(hub.activities.ranked.map(\.activity.key) == [key])

    hub.plugins.setEnabled(false, for: id)
    #expect(hub.activities.ranked.isEmpty)
  }
}
