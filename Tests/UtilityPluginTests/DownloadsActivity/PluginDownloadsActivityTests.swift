import Foundation
import NotchCore
import NotchPluginSDK
import NotchTestSupport
import Testing

@testable import PluginDownloadsActivity

@MainActor
struct PluginDownloadsActivityTests {
  private let store = InMemoryStore()
  private let hub: NotchHub
  private let clock = TestClock()
  private let folder: FakeDownloadsFolder
  private let opened = OpenedURLs()
  private let revealed = OpenedURLs()
  private let id = DownloadsActivityPlugin.manifest.id

  init() {
    hub = NotchHub(store: store)
    folder = FakeDownloadsFolder(clock: clock)
  }

  private func makePlugin() -> DownloadsActivityPlugin {
    DownloadsActivityPlugin(
      folder: folder,
      clock: DownloadsClock(
        now: { [clock] in clock.now }, sleep: { [clock] in try await clock.sleep($0) }),
      open: { [opened] in opened.record($0) },
      reveal: { [revealed] in revealed.record($0) }
    )
  }

  @discardableResult
  private func start() async throws -> DownloadsModel {
    try hub.plugins.register(DownloadsActivityPlugin.self) { makePlugin() }
    hub.plugins.setEnabled(true, for: id)
    await settle()
    return try model()
  }

  /// Starts the plugin and presses Connect.
  @discardableResult
  private func connected() async throws -> DownloadsModel {
    let model = try await start()
    model.connect()
    await settle()
    return model
  }

  private func model() throws -> DownloadsModel {
    let plugin = try #require(hub.plugins.activePlugin(id) as? DownloadsActivityPlugin)
    return try #require(plugin.model)
  }

  private var activities: [LiveActivity] { hub.activities.ranked.map(\.activity) }
  private var titles: [String] { activities.map(\.title) }

  /// A directory event: the browser added, renamed or removed something.
  private func change() async {
    folder.emit()
    await settle()
  }

  private func elapse(_ seconds: TimeInterval) async {
    await clock.advance(by: seconds)
  }

  // MARK: Manifest

  @Test func manifestDeclaresTheDownloadsFolder() {
    let manifest = DownloadsActivityPlugin.manifest
    #expect(manifest.id == PluginID("dev.notchhub.downloads-activity"))
    #expect(!manifest.isEnabledByDefault)
    #expect(manifest.tabGroup == .files)
    #expect(manifest.permissions == [.downloadsFolder])
  }

  // MARK: Nothing before Connect

  @Test func theFolderIsNotTouchedBeforeConnect() async throws {
    // A download is already running, and a finished file lies there.
    folder.put("movie.mp4.crdownload", size: 100)
    folder.put("old.pdf", size: 1)
    let model = try await start()
    await elapse(30)
    _ = model.downloads
    _ = model.recent
    model.refreshAvailability()
    #expect(model.access == .notConnected)
    #expect(folder.touchCount == 0)
    #expect(clock.sleeperCount == 0)
    #expect(activities.isEmpty)
  }

  @Test func startOnlyOffersToConnect() async throws {
    try await start()
    #expect(hub.commands.search("Connect Downloads").count == 1)
    #expect(folder.touchCount == 0)
  }

  @Test func connectingThroughTheCommandPaletteAsksAndWatches() async throws {
    try await start()
    let command = try #require(hub.commands.search("Connect Downloads").first)
    #expect(hub.commands.perform(command.id))
    await settle()
    #expect(folder.requestCount == 1)
    #expect(folder.watchCount == 1)
    #expect(try model().access == .granted)
    #expect(hub.commands.search("Connect Downloads").isEmpty)
  }

  @Test func disabledPluginNeverTouchesTheFolder() async throws {
    // The user switched the plugin off before it was ever created.
    try hub.plugins.register(DownloadsActivityPlugin.self) { makePlugin() }
    hub.plugins.setEnabled(false, for: id)
    await settle()
    let touches = folder.touchCount
    await elapse(30)
    #expect(hub.plugins.activePlugin(id) == nil)
    #expect(folder.touchCount == touches)
    #expect(touches == 0)
    #expect(clock.sleeperCount == 0)
    #expect(hub.commands.search("Downloads").isEmpty)
  }

  @Test func connectingTwiceAsksOnce() async throws {
    let model = try await start()
    model.connect()
    model.connect()
    await settle()
    model.connect()
    await settle()
    #expect(folder.requestCount == 1)
    #expect(folder.watchCount == 1)
  }

  // MARK: Access

  @Test func grantedAccessAdoptsFinishedFilesSilently() async throws {
    folder.put("old.pdf", size: 10)
    folder.put("older.zip", size: 10)
    let model = try await connected()
    #expect(model.access == .granted)
    #expect(activities.isEmpty)
    #expect(model.recent.isEmpty)
    #expect(clock.sleeperCount == 0)
  }

  @Test func deniedAccessExplainsAndOffersSettings() async throws {
    folder.requestStatus = .denied
    let model = try await connected()
    #expect(model.access == .denied)
    #expect(folder.watchCount == 0)
    #expect(folder.readCount == 0)
    model.openPrivacySettings()
    #expect(
      opened.urls == [
        URL(
          string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders")!
      ])
    #expect(hub.commands.search("Check Downloads Access").count == 1)
  }

  @Test func checkingAgainAfterAllowingItInSettingsWorks() async throws {
    folder.requestStatus = .denied
    let model = try await connected()
    #expect(model.access == .denied)
    folder.requestStatus = .granted
    model.connect()
    await settle()
    #expect(model.access == .granted)
    #expect(folder.liveWatches == 1)
    #expect(folder.requestCount == 2)
  }

  @Test func aMissingFolderIsUnavailable() async throws {
    folder.requestStatus = .missing
    let model = try await connected()
    #expect(model.access == .unavailable)
    #expect(folder.watchCount == 0)
  }

  @Test func aWatchThatCannotBeOpenedIsReported() async throws {
    folder.watchError = .accessDenied
    #expect(try await connected().access == .denied)
  }

  @Test func accessRevokedWhileRunningTearsEverythingDown() async throws {
    folder.put("a.zip.crdownload", size: 10)
    let model = try await connected()
    await change()
    #expect(titles == ["a.zip"])
    folder.readError = .accessDenied
    await elapse(1)
    #expect(model.access == .denied)
    #expect(activities.isEmpty)
    #expect(folder.liveWatches == 0)
    #expect(clock.sleeperCount == 0)
    #expect(hub.commands.search("Check Downloads Access").count == 1)
  }

  @Test func theFolderDisappearingIsUnavailable() async throws {
    folder.put("a.zip.crdownload", size: 10)
    let model = try await connected()
    await change()
    folder.emit(.folderUnavailable)
    await settle()
    #expect(model.access == .unavailable)
    #expect(activities.isEmpty)
    #expect(folder.liveWatches == 0)
  }

  @Test func aTemporaryReadErrorKeepsTheDownloads() async throws {
    folder.put("a.zip.crdownload", size: 10)
    let model = try await connected()
    await change()
    folder.readError = .failed
    await elapse(1)
    #expect(model.access == .granted)
    #expect(titles == ["a.zip"])
    folder.readError = nil
    folder.grow("a.zip.crdownload", to: 99)
    await elapse(1)
    #expect(activities.first?.content == .text("99 B"))
  }

  @Test func readErrorsThatNeverEndGiveUp() async throws {
    folder.put("a.zip.crdownload", size: 10)
    let model = try await connected()
    await change()
    folder.readError = .failed
    for _ in 0..<DownloadsModel.maxFailures {
      await elapse(1)
    }
    #expect(model.access == .unavailable)
    #expect(clock.sleeperCount == 0)
    #expect(activities.isEmpty)
  }

  // MARK: Detection of each browser

  @Test func chromeShowsTheSizeSoFarAndNoPercentage() async throws {
    try await connected()
    folder.put("movie.mp4.crdownload", size: 5_000_000)
    await change()
    let activity = try #require(activities.first)
    #expect(activities.count == 1)
    #expect(activity.title == "movie.mp4")
    #expect(activity.content == .text("5.0 MB"))
  }

  @Test func safariShowsARealProgressBar() async throws {
    try await connected()
    folder.put("movie.mp4.download", size: 250, expected: 1000, directory: true)
    await change()
    #expect(activities.first?.content == .progress(0.25))
    folder.grow("movie.mp4.download", to: 500)
    await elapse(1)
    #expect(activities.first?.content == .progress(0.5))
  }

  @Test(arguments: ["a.zip.crdownload", "a.zip.part", "a.zip.partial", "a.zip.download"])
  func everyPartialFormatIsDetected(name: String) async throws {
    try await connected()
    folder.put(name, size: 42, directory: name.hasSuffix(".download"))
    await change()
    #expect(titles == ["a.zip"])
  }

  @Test func otherFilesAndHiddenFilesAreNotDownloads() async throws {
    try await connected()
    folder.put("notes.txt", size: 1)
    folder.put(".hidden.crdownload", size: 1)
    folder.put("a.crdownloadx", size: 1)
    await change()
    #expect(activities.isEmpty)
    #expect(clock.sleeperCount == 0)
  }

  @Test func aStalePartialFileFromLastMonthIsIgnored() async throws {
    folder.put(
      "abandoned.zip.crdownload", size: 10, modified: clock.now.addingTimeInterval(-86_400))
    try await connected()
    #expect(activities.isEmpty)
    #expect(clock.sleeperCount == 0)
  }

  @Test func aDownloadAlreadyRunningWhenConnectingIsAdopted() async throws {
    folder.put("running.zip.crdownload", size: 10)
    try await connected()
    #expect(titles == ["running.zip"])
    #expect(clock.sleeperCount == 1)
  }

  @Test func anIgnoredPartialThatGrowsLaterIsAdopted() async throws {
    folder.put("slow.zip.crdownload", size: 10, modified: clock.now.addingTimeInterval(-3600))
    try await connected()
    #expect(activities.isEmpty)
    folder.grow("slow.zip.crdownload", to: 50)
    await change()
    #expect(titles == ["slow.zip"])
  }

  // MARK: The once-per-second read

  @Test func nothingSleepsWhileNothingDownloads() async throws {
    try await connected()
    #expect(clock.sleeperCount == 0)
    await elapse(60)
    #expect(folder.readCount == 1)
  }

  @Test func oneTaskReadsSizesWhileADownloadRuns() async throws {
    try await connected()
    folder.put("a.zip.crdownload", size: 1000)
    await change()
    #expect(clock.sleeperCount == 1)
    let reads = folder.readCount
    folder.grow("a.zip.crdownload", to: 2000)
    await elapse(1)
    #expect(folder.readCount == reads + 1)
    #expect(folder.sizeReadCount == 1)
    #expect(activities.first?.content == .text("2 KB"))
    #expect(clock.sleeperCount == 1)
    folder.grow("a.zip.crdownload", to: 3000)
    await elapse(1)
    #expect(activities.first?.content == .text("3 KB"))
  }

  @Test func theTickStopsWhenTheLastDownloadEnds() async throws {
    try await connected()
    folder.put("a.zip.crdownload", size: 1000)
    folder.put("b.zip.crdownload", size: 1000)
    await change()
    #expect(clock.sleeperCount == 1)
    folder.rename("a.zip.crdownload", to: "a.zip")
    await change()
    #expect(clock.sleeperCount == 2)  // the tick for b, and the dismissal of a
    folder.rename("b.zip.crdownload", to: "b.zip")
    await change()
    #expect(clock.sleeperCount == 2)  // the dismissals of a and b; no tick
    await elapse(8)
    #expect(clock.sleeperCount == 0)
    #expect(activities.isEmpty)
  }

  @Test func aBurstOfEventsDuringAScanCostsOneMoreScan() async throws {
    try await connected()
    #expect(folder.fullReadCount == 1)
    folder.holdsReads = true
    folder.put("a.zip.crdownload", size: 10)
    folder.emit()
    await settle()
    #expect(folder.fullReadCount == 2)  // in flight
    for _ in 0..<10 {
      folder.emit()
    }
    await settle()
    #expect(folder.fullReadCount == 2)  // still the same one
    folder.holdsReads = false
    folder.releaseReads()
    await settle()
    // The ten events asked for exactly one more.
    #expect(folder.fullReadCount == 3)
    #expect(titles == ["a.zip"])
  }

  // MARK: Completion

  @Test func theRenameToTheFinalNameFinishesTheDownload() async throws {
    let model = try await connected()
    folder.put("report.pdf.crdownload", size: 1000)
    await change()
    folder.remove("report.pdf.crdownload")
    folder.put("report.pdf", size: 2_400_000)
    await change()

    #expect(titles == ["report.pdf"])
    let activity = try #require(activities.first)
    #expect(activity.content == .text("Finished · 2.4 MB"))
    #expect(activity.action?.title == "Reveal")
    #expect(model.recent.map(\.name) == ["report.pdf"])
    #expect(model.downloads.isEmpty)
    #expect(clock.sleeperCount == 1)  // the dismissal timer only
  }

  @Test func theRevealButtonOfTheActivityShowsTheFileInFinder() async throws {
    try await connected()
    folder.put("report.pdf.crdownload", size: 1000)
    await change()
    folder.rename("report.pdf.crdownload", to: "report.pdf")
    await change()
    let published = try #require(hub.activities.ranked.first)
    #expect(hub.performAction(of: published))
    #expect(revealed.urls == [URL(filePath: "/Downloads/report.pdf")])
  }

  @Test func revealingAFileThatIsGoneDoesNothing() async throws {
    let model = try await connected()
    folder.put("report.pdf.crdownload", size: 1000)
    await change()
    folder.rename("report.pdf.crdownload", to: "report.pdf")
    await change()
    folder.remove("report.pdf")
    let item = try #require(model.recent.first)
    model.reveal(item.id)
    #expect(revealed.urls.isEmpty)
    #expect(model.recent.first?.isMissing == true)
  }

  @Test func safariMovesTheFileOutBeforeItDeletesTheBundle() async throws {
    let model = try await connected()
    folder.put("a.zip.download", size: 900, expected: 1000, directory: true)
    await change()
    folder.put("a.zip", size: 1000)
    await change()
    // The bundle is still there, so the download is not over yet.
    #expect(model.recent.isEmpty)
    folder.remove("a.zip.download")
    await change()
    #expect(model.recent.map(\.name) == ["a.zip"])
    #expect(model.recent.first?.size == 1000)
  }

  @Test func aFinishedFolderHasNoSize() async throws {
    let model = try await connected()
    folder.put("a.zip.crdownload", size: 1000)
    await change()
    folder.remove("a.zip.crdownload")
    folder.put("a", directory: true)
    folder.put("a.zip", size: 0, directory: true)
    await change()
    #expect(model.recent.first?.size == nil)
    #expect(activities.first?.content == .text("Finished"))
  }

  @Test func filesThatAppearWithoutADownloadAreNotAnnounced() async throws {
    let model = try await connected()
    folder.put("saved.pdf", size: 10)
    await change()
    #expect(activities.isEmpty)
    #expect(model.recent.isEmpty)
  }

  // MARK: Cancelled downloads

  @Test func aPartialFileThatVanishesIsCancelledWithoutAFinishedActivity() async throws {
    let model = try await connected()
    folder.put("a.zip.crdownload", size: 1000)
    await change()
    folder.remove("a.zip.crdownload")
    await change()
    // One more look before giving up, in case the listing caught a rename half way.
    #expect(titles == ["a.zip"])
    await elapse(1)
    #expect(activities.isEmpty)
    #expect(model.recent.isEmpty)
    #expect(clock.sleeperCount == 0)
  }

  @Test func aRenameCaughtHalfWayIsStillFinished() async throws {
    let model = try await connected()
    folder.put("a.zip.crdownload", size: 1000)
    await change()
    // A listing that sees neither the partial nor the final.
    folder.remove("a.zip.crdownload")
    await change()
    folder.put("a.zip", size: 1000)
    await elapse(1)
    #expect(model.recent.map(\.name) == ["a.zip"])
    #expect(titles == ["a.zip"])
    #expect(activities.first?.content == .text("Finished · 1 KB"))
  }

  @Test func aFileThatWasAlreadyThereDoesNotFinishADownload() async throws {
    // Chrome never reuses a taken name, so an unchanged `a.zip` is somebody else's file.
    folder.put("a.zip", size: 77)
    let model = try await connected()
    folder.put("a.zip.crdownload", size: 10)
    await change()
    folder.remove("a.zip.crdownload")
    await change()
    await elapse(1)
    #expect(model.recent.isEmpty)
    #expect(activities.isEmpty)
  }

  // MARK: Names that changed

  @Test(arguments: [
    ("report.pdf.crdownload", "report (1).pdf"),
    ("report.pdf.part", "report(1).pdf"),
    ("report.pdf.download", "report 2.pdf"),
    ("report.pdf.partial", "report.pdf"),
  ])
  func theFinalNameMayDifferFromTheStem(partial: String, final: String) async throws {
    let model = try await connected()
    folder.put(partial, size: 100, directory: partial.hasSuffix(".download"))
    await change()
    folder.remove(partial)
    folder.put(final, size: 100)
    await change()
    #expect(model.recent.map(\.name) == [final])
    #expect(titles == [final])
  }

  @Test func twoDownloadsOfOneNameEachGetTheirOwnFile() async throws {
    let model = try await connected()
    folder.put("report.pdf.crdownload", size: 100)
    folder.put("report (1).pdf.crdownload", size: 100)
    await change()
    folder.remove("report.pdf.crdownload")
    folder.remove("report (1).pdf.crdownload")
    folder.put("report.pdf", size: 111)
    folder.put("report (1).pdf", size: 222)
    await change()
    let sizes = Dictionary(uniqueKeysWithValues: model.recent.map { ($0.name, $0.size) })
    #expect(sizes == ["report.pdf": 111, "report (1).pdf": 222])
  }

  @Test func aTakenNameStillGetsItsVariant() async throws {
    // `report.pdf` was downloaded before; the new download of it finishes as `report (1).pdf`.
    folder.put("report.pdf", size: 5)
    let model = try await connected()
    folder.put("report.pdf.crdownload", size: 100)
    await change()
    folder.remove("report.pdf.crdownload")
    folder.put("report (1).pdf", size: 100)
    await change()
    #expect(model.recent.map(\.name) == ["report (1).pdf"])
  }

  @Test func firefoxsEmptyPlaceholderIsNotTheFinishedFile() async throws {
    let model = try await connected()
    // Firefox creates the final name empty, next to the partial file.
    folder.put("report.pdf", size: 0)
    folder.put("report.pdf.part", size: 10)
    await change()
    #expect(model.recent.isEmpty)
    #expect(model.downloads.map(\.title) == ["report.pdf"])
    #expect(activities.first?.content == .text("10 B"))

    await elapse(1)
    folder.grow("report.pdf.part", to: 5000)
    folder.remove("report.pdf.part")
    folder.put("report.pdf", size: 5000)
    await change()
    #expect(model.recent.map(\.name) == ["report.pdf"])
    #expect(model.recent.first?.size == 5000)
    #expect(titles == ["report.pdf"])
  }

  // MARK: Chrome's temporary names

  @Test func chromesTemporaryNameIsPairedWithTheOnlyNewFile() async throws {
    let model = try await connected()
    folder.put("Unconfirmed 123456.crdownload", size: 1000)
    await change()
    #expect(titles == ["Downloading"])
    folder.remove("Unconfirmed 123456.crdownload")
    folder.put("invoice.pdf", size: 1200)
    await change()
    #expect(model.recent.map(\.name) == ["invoice.pdf"])
  }

  @Test func aTemporaryNameWithTwoCandidatesIsCancelledNotGuessed() async throws {
    let model = try await connected()
    folder.put("Unconfirmed 1.crdownload", size: 1000)
    await change()
    folder.remove("Unconfirmed 1.crdownload")
    folder.put("a.pdf", size: 1200)
    folder.put("b.pdf", size: 1300)
    await change()
    await elapse(1)
    #expect(model.recent.isEmpty)
    #expect(activities.isEmpty)
  }

  @Test func aTemporaryNameThatBecomesARealPartialIsTheSameDownload() async throws {
    let model = try await connected()
    folder.put("Unconfirmed 5.crdownload", size: 1000)
    await change()
    let key = try #require(activities.first?.key)
    folder.remove("Unconfirmed 5.crdownload")
    folder.put("video.mkv.crdownload", size: 1500)
    await change()
    #expect(titles == ["video.mkv"])
    #expect(activities.first?.key == key)
    #expect(model.downloads.count == 1)
    await elapse(1)
    #expect(model.recent.isEmpty)
    #expect(titles == ["video.mkv"])
  }

  // MARK: Many downloads

  @Test func threeDownloadsAreSummarizedInOneActivity() async throws {
    try await connected()
    for name in ["a", "b", "c"] {
      folder.put("\(name).zip.crdownload", size: 1000)
    }
    await change()
    #expect(titles == ["3 downloads"])
    #expect(activities.first?.content == .text("3 KB"))
  }

  @Test func twoDownloadsAreTwoActivities() async throws {
    try await connected()
    folder.put("a.zip.crdownload", size: 1000)
    folder.put("b.zip.crdownload", size: 1000)
    await change()
    #expect(Set(titles) == ["a.zip", "b.zip"])
  }

  @Test func downloadsNeverTakeMoreThanTwoActivitiesWhileTheyComeAndGo() async throws {
    let model = try await connected()
    func check(_ step: String) {
      #expect(activities.count <= 2, "\(step): \(titles)")
    }
    for name in ["a", "b", "c", "d", "e"] {
      folder.put("\(name).zip.crdownload", size: 1000)
      await change()
      check("started \(name)")
    }
    #expect(titles == ["5 downloads"])
    for name in ["a", "b", "c"] {
      folder.rename("\(name).zip.crdownload", to: "\(name).zip")
      await change()
      check("finished \(name)")
    }
    // The newest finished file and a summary of the two that still run.
    #expect(Set(titles) == ["c.zip", "2 downloads"])
    folder.rename("d.zip.crdownload", to: "d.zip")
    await change()
    check("finished d")
    #expect(Set(titles) == ["d.zip", "e.zip"])
    folder.rename("e.zip.crdownload", to: "e.zip")
    await change()
    check("finished e")
    #expect(Set(titles) == ["e.zip", "d.zip"])
    #expect(model.recent.count == 5)
  }

  @Test func theSummaryEndsWhenTheDownloadsDo() async throws {
    try await connected()
    for name in ["a", "b", "c"] {
      folder.put("\(name).zip.crdownload", size: 1000)
    }
    await change()
    for name in ["a", "b", "c"] {
      folder.remove("\(name).zip.crdownload")
    }
    await change()
    await elapse(1)
    #expect(activities.isEmpty)
  }

  // MARK: Auto-dismiss

  private func finishOne(_ name: String = "a.zip") async {
    folder.put("\(name).crdownload", size: 1000)
    await change()
    folder.rename("\(name).crdownload", to: name)
    await change()
  }

  @Test func theFinishedActivityEndsAfterEightSeconds() async throws {
    let model = try await connected()
    await finishOne()
    #expect(titles == ["a.zip"])
    await elapse(7)
    #expect(titles == ["a.zip"])
    await elapse(1)
    #expect(activities.isEmpty)
    #expect(clock.sleeperCount == 0)
    // The file stays in the expanded view.
    #expect(model.recent.map(\.name) == ["a.zip"])
  }

  @Test func theDelayIsConfigurable() async throws {
    let model = try await connected()
    model.preferences.finishedDisplaySeconds = 20
    await finishOne()
    await elapse(19)
    #expect(titles == ["a.zip"])
    await elapse(1)
    #expect(activities.isEmpty)
  }

  @Test func aChangedDelayAppliesToFilesFinishedAfterwards() async throws {
    let model = try await connected()
    await finishOne("a.zip")
    model.preferences.finishedDisplaySeconds = 30
    await finishOne("b.zip")
    await elapse(8)
    #expect(Set(titles) == ["b.zip"])
    await elapse(22)
    #expect(activities.isEmpty)
  }

  @Test func everyFinishedFileHasItsOwnTimer() async throws {
    try await connected()
    await finishOne("a.zip")
    await elapse(5)
    await finishOne("b.zip")
    #expect(Set(titles) == ["a.zip", "b.zip"])
    await elapse(3)
    #expect(titles == ["b.zip"])
    await elapse(5)
    #expect(activities.isEmpty)
  }

  @Test func theDelayIsPersisted() async throws {
    let model = try await start()
    model.preferences.finishedDisplaySeconds = 15
    hub.plugins.setEnabled(false, for: id)
    hub.plugins.setEnabled(true, for: id)
    await settle()
    #expect(try self.model().preferences.finishedDisplaySeconds == 15)
  }

  // MARK: Drag out

  @Test func aFinishedFileIsOfferedOnlyWhileItExists() async throws {
    let model = try await connected()
    await finishOne()
    let item = try #require(model.recent.first)
    #expect(model.availableURL(for: item.id) == URL(filePath: "/Downloads/a.zip"))
    #expect(model.recent.first?.isMissing == false)

    folder.remove("a.zip")
    #expect(model.availableURL(for: item.id) == nil)
    #expect(model.recent.first?.isMissing == true)
  }

  @Test func openingTheViewMarksFilesThatWentAway() async throws {
    let model = try await connected()
    await finishOne()
    folder.remove("a.zip")
    model.refreshAvailability()
    #expect(model.recent.first?.isMissing == true)
    folder.put("a.zip", size: 1)
    model.refreshAvailability()
    #expect(model.recent.first?.isMissing == false)
  }

  @Test func theListKeepsTheFiveNewestFinishedFiles() async throws {
    let model = try await connected()
    for index in 1...7 {
      await finishOne("f\(index).zip")
      await elapse(9)
    }
    #expect(model.recent.map(\.name) == ["f3.zip", "f4.zip", "f5.zip", "f6.zip", "f7.zip"])
  }

  @Test func filesCanBeRemovedFromTheListAndTheListCleared() async throws {
    let model = try await connected()
    await finishOne("a.zip")
    await finishOne("b.zip")
    let first = try #require(model.recent.first)
    model.dismiss(first.id)
    #expect(model.recent.map(\.name) == ["b.zip"])
    #expect(titles == ["b.zip"])
    model.clearRecent()
    await settle()
    #expect(model.recent.isEmpty)
    #expect(activities.isEmpty)
    #expect(clock.sleeperCount == 0)
  }

  // MARK: Paused downloads

  @Test func aDownloadThatStopsGrowingGoesQuietAndWakesAtTheNextFolderEvent() async throws {
    let model = try await connected()
    folder.put("paused.zip.crdownload", size: 1000)
    await change()
    #expect(clock.sleeperCount == 1)
    await elapse(DownloadsTracker.stallTimeout + 1)
    #expect(activities.isEmpty)
    #expect(model.downloads.isEmpty)
    // Nothing is polled for it any more.
    #expect(clock.sleeperCount == 0)

    // Growing raises no folder event, so a resumed download is noticed at the next one (a known
    // limitation: nothing polls a paused download).
    folder.grow("paused.zip.crdownload", to: 5000)
    await elapse(30)
    #expect(activities.isEmpty)
    await change()
    #expect(titles == ["paused.zip"])
    #expect(clock.sleeperCount == 1)
  }

  @Test func aPausedDownloadThatFinishesIsStillFinished() async throws {
    let model = try await connected()
    folder.put("paused.zip.crdownload", size: 1000)
    await change()
    await elapse(DownloadsTracker.stallTimeout + 1)
    folder.rename("paused.zip.crdownload", to: "paused.zip")
    await change()
    #expect(model.recent.map(\.name) == ["paused.zip"])
  }

  // MARK: Stop

  @Test func disablingClosesTheWatchAndCancelsEveryTimer() async throws {
    try await connected()
    folder.put("a.zip.crdownload", size: 1000)
    folder.put("b.zip.crdownload", size: 1000)
    await change()
    folder.rename("b.zip.crdownload", to: "b.zip")
    await change()
    #expect(clock.sleeperCount == 2)  // the tick and the dismissal of b.zip
    #expect(folder.liveWatches == 1)
    #expect(activities.count == 2)

    hub.plugins.setEnabled(false, for: id)
    await settle()
    #expect(folder.liveWatches == 0)
    #expect(folder.watches.allSatisfy { $0.cancelCount == 1 })
    #expect(clock.sleeperCount == 0)
    #expect(activities.isEmpty)
    #expect(hub.commands.search("Downloads").isEmpty)
    #expect(hub.commands.search("Reveal").isEmpty)
  }

  @Test func stopCancelsTheWatchBeforeReturning() async throws {
    let model = try await connected()
    let plugin = try #require(hub.plugins.activePlugin(id) as? DownloadsActivityPlugin)
    plugin.stop()
    #expect(folder.liveWatches == 0)
    #expect(plugin.model == nil)
    _ = model
  }

  @Test func eventsAfterStopAreIgnored() async throws {
    try await connected()
    folder.put("a.zip.crdownload", size: 1000)
    await change()
    hub.plugins.setEnabled(false, for: id)
    await settle()
    let reads = folder.readCount
    folder.put("b.zip.crdownload", size: 1)
    await change()
    await elapse(10)
    #expect(folder.readCount == reads)
    #expect(activities.isEmpty)
  }

  @Test func aScanInFlightWhenStoppedPublishesNothing() async throws {
    try await connected()
    folder.holdsReads = true
    folder.put("a.zip.crdownload", size: 1000)
    folder.emit()
    await settle()
    #expect(folder.fullReadCount == 2)  // the first scan, and the one that is waiting
    hub.plugins.setEnabled(false, for: id)
    folder.releaseReads()
    await settle()
    #expect(activities.isEmpty)
    #expect(clock.sleeperCount == 0)
  }

  @Test func aScanInFlightWhenAccessIsRevokedIsDropped() async throws {
    let model = try await connected()
    folder.holdsReads = true
    folder.put("a.zip.crdownload", size: 1000)
    folder.emit()
    await settle()
    folder.emit(.folderUnavailable)
    await settle()
    folder.releaseReads()
    await settle()
    #expect(model.access == .unavailable)
    #expect(activities.isEmpty)
    #expect(clock.sleeperCount == 0)
  }

  @Test func disablingWhileThePromptIsOpenDiscardsTheAnswer() async throws {
    let model = try await start()
    model.connect()
    hub.plugins.setEnabled(false, for: id)
    await settle()
    #expect(folder.liveWatches == 0)
    #expect(folder.watchCount == 0)
    #expect(activities.isEmpty)
  }

  @Test func enablingAgainStartsFromScratchAndNotConnected() async throws {
    try await connected()
    folder.put("a.zip.crdownload", size: 1000)
    await change()
    hub.plugins.setEnabled(false, for: id)
    let touches = folder.touchCount
    hub.plugins.setEnabled(true, for: id)
    await settle()
    let model = try self.model()
    #expect(model.access == .notConnected)
    #expect(folder.touchCount == touches)
    #expect(activities.isEmpty)
    model.connect()
    await settle()
    #expect(titles == ["a.zip"])
    #expect(folder.liveWatches == 1)
  }

  // MARK: Review findings

  @Test func aNamedPartialAfterAnOpaqueOneIgnoresFilesThatWereAlreadyThere() async throws {
    // `report (1).pdf` is an old file. Chrome's download of `report.pdf` is cancelled: the old file
    // must not be announced as its result.
    folder.put("report (1).pdf", size: 9)
    folder.put("report.pdf", size: 9)
    let model = try await connected()
    folder.put("Unconfirmed 7.crdownload", size: 100)
    await change()
    folder.remove("Unconfirmed 7.crdownload")
    folder.put("report.pdf.crdownload", size: 150)
    await change()
    folder.remove("report.pdf.crdownload")
    await change()
    await elapse(1)
    #expect(model.recent.isEmpty)
    #expect(activities.isEmpty)
  }

  @Test func aPlainFileCalledDotDownloadIsNotADownload() async throws {
    try await connected()
    folder.put("notes.download", size: 10)
    await change()
    #expect(activities.isEmpty)
    #expect(clock.sleeperCount == 0)
  }

  @Test func aPlistThatCouldNotBeReadDoesNotTurnTheBarIndeterminate() async throws {
    try await connected()
    folder.put("a.zip.download", size: 250, expected: 1000, directory: true)
    await change()
    #expect(activities.first?.content == .progress(0.25))
    // Safari is rewriting its plist: this read has no expected size.
    folder.put("a.zip.download", size: 300, expected: nil, directory: true)
    await elapse(1)
    #expect(activities.first?.content == .progress(0.3))
  }

  @Test func aFailedFirstScanIsRetriedWithoutAFolderEvent() async throws {
    folder.readError = .failed
    let model = try await start()
    folder.put("a.zip.crdownload", size: 10)
    model.connect()
    await settle()
    #expect(model.access == .granted)
    #expect(activities.isEmpty)
    #expect(clock.sleeperCount == 1)
    folder.readError = nil
    await elapse(1)
    #expect(titles == ["a.zip"])
    // Once it works there is nothing to retry.
    folder.remove("a.zip.crdownload")
    await change()
    await elapse(1)
    #expect(clock.sleeperCount == 0)
  }

  @Test func aFailedListingWhileADownloadRunsIsRetriedAsAFullScan() async throws {
    try await connected()
    folder.put("a.zip.crdownload", size: 10)
    await change()
    folder.readError = .failed
    folder.put("b.zip.crdownload", size: 10)
    await change()
    #expect(titles == ["a.zip"])
    folder.readError = nil
    let fullReads = folder.fullReadCount
    await elapse(1)
    #expect(folder.fullReadCount == fullReads + 1)
    #expect(Set(titles) == ["a.zip", "b.zip"])
  }
}
