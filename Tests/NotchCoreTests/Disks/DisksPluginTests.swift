import Foundation
import NotchCore
import NotchPluginSDK
import Testing

@testable import PluginDisks

@MainActor
struct DisksPluginTests {
  private let store = InMemoryStore()
  private let hub: NotchHub
  private let source = DisksFakeSource()
  private let ejector = DisksFakeEjector()
  private let clock = TestClock()
  private let id = DisksPlugin.manifest.id

  init() {
    hub = NotchHub(store: store)
  }

  private func makePlugin() -> DisksPlugin {
    DisksPlugin(
      source: source, ejector: ejector,
      clock: DiskClock(
        now: { [clock] in clock.now }, sleep: { [clock] in try await clock.sleep($0) }))
  }

  @discardableResult
  private func start(volumes: [DiskVolume] = []) async throws -> DisksModel {
    source.volumes = volumes
    try hub.plugins.register(DisksPlugin.self) { makePlugin() }
    await settle()
    return try model()
  }

  private func model() throws -> DisksModel {
    let plugin = try #require(hub.plugins.activePlugin(id) as? DisksPlugin)
    return try #require(plugin.model)
  }

  private var activities: [LiveActivity] { hub.activities.ranked.map(\.activity) }

  private func elapse(_ seconds: TimeInterval) async {
    await clock.advance(by: seconds)
  }

  // MARK: Manifest and start

  @Test func manifestNeedsNoPermission() {
    let manifest = DisksPlugin.manifest
    #expect(manifest.id == PluginID("dev.notchhub.disks"))
    #expect(manifest.permissions.isEmpty)
    #expect(manifest.category == .system)
    #expect(manifest.isEnabledByDefault)
  }

  @Test func startOnlyObservesAndAdoptsMountedVolumesSilently() async throws {
    let model = try await start(volumes: [.backup, .boot])

    #expect(source.liveObservations == 1)
    #expect(source.snapshotCount == 1)
    #expect(source.callLog == ["observe", "snapshot"])
    #expect(model.volumes == [.backup])
    #expect(activities.isEmpty)
    // No timer, no task: nothing sleeps and nothing was ejected.
    #expect(clock.sleeperCount == 0)
    #expect(ejector.ejected.isEmpty)
    await elapse(10_000)
    #expect(source.snapshotCount == 1)
  }

  @Test func disabledPluginNeverTouchesTheSource() async throws {
    source.volumes = [.backup]
    try hub.plugins.register(DisksPlugin.self) { makePlugin() }
    hub.plugins.setEnabled(false, for: id)
    let secondHub = NotchHub(store: store)
    var created = 0
    try secondHub.plugins.register(DisksPlugin.self) {
      created += 1
      return makePlugin()
    }
    await settle()

    #expect(created == 0)
    // The first hub started the plugin once before it was disabled; nothing more happened.
    #expect(source.observations.count == 1)
    #expect(source.liveObservations == 0)
    await elapse(1000)
    #expect(clock.sleeperCount == 0)
    #expect(activities.isEmpty)
  }

  // MARK: Connect

  @Test func mountingADrivePublishesAShortActivity() async throws {
    let model = try await start()
    source.mount(.backup)

    #expect(model.volumes == [.backup])
    #expect(activities.map(\.title) == ["Backup connected"])
    #expect(activities.first?.content == .text("588 GB free"))

    await elapse(DisksModel.connectActivityDuration + 1)
    #expect(activities.isEmpty)
    #expect(model.volumes == [.backup])
    #expect(clock.sleeperCount == 0)
  }

  @Test func mountingAnIgnoredVolumeAnnouncesNothing() async throws {
    let model = try await start()
    for volume in [DiskVolume.share, .image, .internalData] {
      source.mount(volume)
    }

    #expect(model.volumes.isEmpty)
    #expect(activities.isEmpty)
    #expect(clock.sleeperCount == 0)
  }

  @Test func includingNetworkSharesListsThemFromTheMountedSet() async throws {
    let model = try await start(volumes: [.share])
    #expect(model.volumes.isEmpty)

    model.preferences.includesNetworkVolumes = true
    #expect(model.volumes == [.share])
  }

  @Test func preferencesPersistAcrossRestarts() async throws {
    let model = try await start(volumes: [.share, .image])
    model.preferences.includesNetworkVolumes = true
    model.preferences.showsConnectActivity = false

    let secondHub = NotchHub(store: store)
    try secondHub.plugins.register(DisksPlugin.self) { makePlugin() }
    await settle()
    let restored = try #require(
      (secondHub.plugins.activePlugin(id) as? DisksPlugin)?.model)
    #expect(restored.preferences.includesNetworkVolumes)
    #expect(!restored.preferences.showsConnectActivity)
    #expect(!restored.preferences.includesDiskImages)
    #expect(restored.volumes == [.share])
  }

  @Test func theActivityCanBeTurnedOff() async throws {
    let model = try await start()
    model.preferences.showsConnectActivity = false
    source.mount(.stick)

    #expect(activities.isEmpty)
    #expect(model.volumes == [.stick])
  }

  @Test func turningTheActivityOffEndsOneOnScreen() async throws {
    let model = try await start()
    source.mount(.stick)
    #expect(activities.count == 1)

    model.preferences.showsConnectActivity = false
    #expect(activities.isEmpty)
    #expect(clock.sleeperCount == 0)
  }

  @Test func aRepeatedMountEventDoesNotAnnounceTwice() async throws {
    try await start()
    source.mount(.stick)
    await elapse(DisksModel.connectActivityDuration + 1)
    source.emit(.mounted(.stick))

    #expect(activities.isEmpty)
  }

  @Test func announcementsAreCapped() async throws {
    try await start()
    source.mount(.stick)
    source.mount(.backup)
    source.mount(.sdCard)

    #expect(activities.count == DisksModel.maxVisibleAnnouncements)
  }

  @Test func unmountingEndsTheActivityAndRemovesTheVolume() async throws {
    let model = try await start()
    source.mount(.stick)
    source.unmount(.stick)

    #expect(model.volumes.isEmpty)
    #expect(activities.isEmpty)
    #expect(clock.sleeperCount == 0)
  }

  @Test func willUnmountEndsTheActivityButKeepsTheVolumeUntilItIsGone() async throws {
    let model = try await start()
    source.mount(.stick)
    source.willUnmount(.stick)

    #expect(activities.isEmpty)
    #expect(model.volumes == [.stick])
  }

  @Test func aRescanAdoptsChangesSilently() async throws {
    let model = try await start(volumes: [.stick])
    source.volumes = [.backup]
    source.emit(.rescan)

    #expect(model.volumes == [.backup])
    #expect(activities.isEmpty)
  }

  // MARK: Free space refresh

  @Test func showingTheTabRefreshesAtMostEveryTenSeconds() async throws {
    let model = try await start(volumes: [.stick])
    #expect(source.snapshotCount == 1)

    model.refreshIfStale()
    #expect(source.snapshotCount == 1)

    source.volumes = [DiskVolume.stick.with(availableBytes: 1_000_000_000)]
    await elapse(DisksModel.refreshInterval - 1)
    model.refreshIfStale()
    #expect(source.snapshotCount == 1)

    await elapse(1)
    model.refreshIfStale()
    #expect(source.snapshotCount == 2)
    #expect(model.volumes.first?.availableBytes == 1_000_000_000)

    model.refreshIfStale()
    #expect(source.snapshotCount == 2)
    // Reading again never schedules anything.
    #expect(clock.sleeperCount == 0)
  }

  // MARK: Eject

  @Test func ejectSucceedsAndShowsSafeToRemove() async throws {
    let model = try await start()
    source.mount(.stick)
    ejector.holds = true
    model.eject(.stick)
    await settle()

    #expect(model.ejectStates[DiskVolume.stick.mountPath] == .ejecting)
    #expect(ejector.ejected == ["/Volumes/STICK"])

    ejector.finish()
    await settle()
    #expect(model.ejectStates.isEmpty)
    #expect(model.volumes.isEmpty)
    #expect(
      model.notice == DiskEjectNotice(volumeName: "STICK", text: "Safe to remove", isSuccess: true))
    #expect(activities.map(\.title) == ["STICK ejected"])
    #expect(activities.first?.content == .text("Safe to remove"))

    // The unmount notification that follows changes nothing.
    source.unmount(.stick)
    #expect(model.notice?.isSuccess == true)

    await elapse(DisksModel.noticeDuration + 1)
    #expect(model.notice == nil)
    #expect(activities.isEmpty)
    #expect(clock.sleeperCount == 0)
  }

  @Test func ejectFailureShowsTheRealReasonAndKeepsTheVolume() async throws {
    let model = try await start()
    source.mount(.stick)
    ejector.failure = DisksBusyError()
    model.eject(.stick)
    await settle()

    #expect(
      model.ejectStates[DiskVolume.stick.mountPath]
        == .failed("The disk is in use by another application."))
    #expect(model.volumes == [.stick])
    #expect(model.notice == nil)
    #expect(!activities.contains { $0.title == "STICK ejected" })

    // Trying again is allowed and clears the old message while it runs.
    ejector.failure = nil
    ejector.holds = true
    model.eject(.stick)
    await settle()
    #expect(model.ejectStates[DiskVolume.stick.mountPath] == .ejecting)
    #expect(ejector.ejected.count == 2)
    ejector.finish()
    await settle()
    #expect(model.volumes.isEmpty)
  }

  @Test func aSecondEjectWhileOneRunsIsIgnored() async throws {
    let model = try await start()
    source.mount(.stick)
    ejector.holds = true
    model.eject(.stick)
    model.eject(.stick)
    await settle()

    #expect(ejector.ejected.count == 1)
    ejector.finish()
    await settle()
  }

  @Test func onlyMountedVolumesCanBeEjected() async throws {
    let model = try await start()
    model.eject(.backup)
    await settle()

    #expect(ejector.ejected.isEmpty)
    #expect(model.ejectStates.isEmpty)
  }

  @Test func dismissingAFailureClearsTheRow() async throws {
    let model = try await start()
    source.mount(.stick)
    ejector.failure = DisksBusyError()
    model.eject(.stick)
    await settle()
    model.dismissFailure(of: .stick)

    #expect(model.ejectStates.isEmpty)
  }

  @Test func theVolumeGoingAwayDuringEjectDoesNotLeaveAStaleState() async throws {
    let model = try await start()
    source.mount(.stick)
    ejector.holds = true
    model.eject(.stick)
    await settle()
    source.unmount(.stick)
    ejector.finish()
    await settle()

    #expect(model.ejectStates.isEmpty)
    #expect(model.volumes.isEmpty)
    #expect(model.notice?.isSuccess == true)
  }

  // MARK: Stop

  @Test func stopReleasesEverythingAndDropsLateEvents() async throws {
    let model = try await start()
    source.mount(.stick)
    source.mount(.backup)
    ejector.holds = true
    model.eject(.stick)
    await settle()

    hub.plugins.setEnabled(false, for: id)
    await settle()

    #expect(source.liveObservations == 0)
    #expect(activities.isEmpty)
    #expect(clock.sleeperCount == 0)

    // The fake keeps delivering; the model must not react.
    source.mount(.sdCard)
    source.emit(.rescan)
    ejector.finish()
    await settle()
    #expect(activities.isEmpty)
    #expect(model.volumes.isEmpty)
    #expect(model.notice == nil)
    model.eject(.backup)
    model.refreshIfStale()
    #expect(ejector.ejected == ["/Volumes/STICK"])
    #expect(source.snapshotCount == 1)
  }

  @Test func stopIsIdempotent() async throws {
    let model = try await start()
    model.stop()
    model.stop()
    #expect(source.observations.first?.cancelCount == 1)
  }
}
