import Foundation
import NotchPluginSDK
import Testing

@testable import PluginDownloadsActivity

struct DownloadActivityPlannerTests {
  private func download(
    _ id: Int, received: Int64 = 500, expected: Int64? = nil, name: String? = nil
  ) -> TrackedDownload {
    let fileName = name ?? "file\(id).zip"
    return TrackedDownload(
      id: id, partialName: fileName + ".crdownload",
      name: PartialName(fileName: fileName + ".crdownload")!, received: received,
      expected: expected, lastGrowth: .distantPast, baseline: [:])
  }

  private func finished(_ id: Int, size: Int64? = 2_000_000) -> FinishedDownload {
    FinishedDownload(id: id, name: "done\(id).pdf", size: size)
  }

  private func keys(_ downloads: Int, _ finished: Int) -> [String] {
    DownloadActivityPlanner.plan(
      downloads: (1...max(downloads, 1)).prefix(downloads).map { download($0) },
      finished: (100...(100 + max(finished, 1))).prefix(finished).map { self.finished($0) }
    ).map(\.key)
  }

  @Test func oneDownloadIsOneActivity() throws {
    let plan = DownloadActivityPlanner.plan(downloads: [download(1)], finished: [])
    let activity = try #require(plan.first)
    #expect(plan.count == 1)
    #expect(activity.title == "file1.zip")
    #expect(activity.key == "downloads.progress.1")
  }

  @Test func aKnownTotalIsAProgressBar() throws {
    let plan = DownloadActivityPlanner.plan(
      downloads: [download(1, received: 250, expected: 1000)], finished: [])
    #expect(plan.first?.content == .progress(0.25))
  }

  @Test func anUnknownTotalIsTheSizeSoFarNeverAPercentage() throws {
    let plan = DownloadActivityPlanner.plan(
      downloads: [download(1, received: 12_345_678)], finished: [])
    #expect(plan.first?.content == .text("12.3 MB"))
  }

  @Test func aTotalSmallerThanTheDataIsClamped() throws {
    let plan = DownloadActivityPlanner.plan(
      downloads: [download(1, received: 2000, expected: 1000)], finished: [])
    #expect(plan.first?.content == .progress(1))
  }

  @Test func aNonsenseTotalIsIgnored() {
    #expect(download(1, expected: 0).fraction == nil)
    #expect(download(1, expected: -5).fraction == nil)
  }

  @Test func chromesTemporaryNameReadsDownloading() throws {
    let temporary = TrackedDownload(
      id: 1, partialName: "Unconfirmed 9.crdownload",
      name: PartialName(fileName: "Unconfirmed 9.crdownload")!, received: 1, expected: nil,
      lastGrowth: .distantPast, baseline: [:])
    #expect(
      DownloadActivityPlanner.plan(downloads: [temporary], finished: []).first?.title
        == "Downloading")
  }

  @Test func theFinishedActivityOffersRevealAndTheSize() throws {
    let activity = try #require(
      DownloadActivityPlanner.plan(downloads: [], finished: [finished(7)]).first)
    #expect(activity.key == "downloads.finished.7")
    #expect(activity.title == "done7.pdf")
    #expect(activity.content == .text("Finished · 2.0 MB"))
    #expect(
      activity.action == LiveActivity.Action(title: "Reveal", commandKey: "downloads.reveal.7"))
  }

  @Test func aFinishedFolderHasNoSize() throws {
    let activity = try #require(
      DownloadActivityPlanner.plan(downloads: [], finished: [finished(7, size: nil)]).first)
    #expect(activity.content == .text("Finished"))
  }

  @Test(arguments: [0, 1, 2, 3, 4, 5, 9])
  func downloadsNeverTakeMoreThanTwoActivities(downloads: Int) {
    for finished in 0...4 {
      #expect(keys(downloads, finished).count <= 2, "\(downloads) downloads, \(finished) finished")
    }
  }

  @Test func twoDownloadsAreTwoActivities() {
    #expect(keys(2, 0) == ["downloads.progress.1", "downloads.progress.2"])
  }

  @Test func threeOrMoreDownloadsAreOneSummary() throws {
    #expect(keys(3, 0) == ["downloads.summary"])
    let plan = DownloadActivityPlanner.plan(
      downloads: (1...5).map { download($0, received: 1000) }, finished: [])
    #expect(plan.map(\.title) == ["5 downloads"])
    #expect(plan.first?.content == .text("5 KB"))
  }

  @Test func theSummaryHasAProgressBarOnlyWhenEveryTotalIsKnown() throws {
    let known = (1...3).map { download($0, received: 100, expected: 400) }
    #expect(
      DownloadActivityPlanner.plan(downloads: known, finished: []).first?.content == .progress(0.25)
    )
    let mixed = known + [download(4, received: 100)]
    #expect(
      DownloadActivityPlanner.plan(downloads: mixed, finished: []).first?.content == .text("400 B"))
  }

  @Test func theNewestFinishedFileKeepsASlotBesideARunningDownload() {
    #expect(keys(1, 2) == ["downloads.finished.101", "downloads.progress.1"])
  }

  @Test func theNewestFinishedFileAndASummary() {
    #expect(keys(3, 1) == ["downloads.finished.100", "downloads.summary"])
    #expect(keys(2, 1) == ["downloads.finished.100", "downloads.summary"])
  }

  @Test func withoutDownloadsTheTwoNewestFinishedFilesShow() {
    // `finished` is oldest first, so the newest is 102.
    let plan = DownloadActivityPlanner.plan(
      downloads: [], finished: [finished(100), finished(101), finished(102)])
    #expect(plan.map(\.key) == ["downloads.finished.102", "downloads.finished.101"])
  }

  @Test(
    arguments: [
      (0, "0 B"), (999, "999 B"), (1000, "1 KB"), (1499, "1 KB"), (12_300, "12 KB"),
      (1_000_000, "1.0 MB"), (24_100_000, "24.1 MB"), (999_950_000, "1.0 GB"),
      (3_200_000_000, "3.2 GB"), (-5, "0 B"),
    ] as [(Int64, String)])
  func formatsSizesLikeFinder(bytes: Int64, text: String) {
    #expect(ByteSize.format(bytes) == text)
  }

  @Test func preferencesAreClampedAndTolerant() throws {
    var preferences = DownloadsPreferences()
    #expect(preferences.finishedDisplaySeconds == 8)
    preferences.finishedDisplaySeconds = 0
    #expect(preferences.finishedDisplaySeconds == 3)
    preferences.finishedDisplaySeconds = 9999
    #expect(preferences.finishedDisplaySeconds == 60)

    let decoder = JSONDecoder()
    #expect(try decoder.decode(DownloadsPreferences.self, from: Data("{}".utf8)) == .init())
    let wrongType = Data(#"{"finishedDisplaySeconds":"soon"}"#.utf8)
    #expect(
      try decoder.decode(DownloadsPreferences.self, from: wrongType).finishedDisplaySeconds == 8)
    let huge = Data(#"{"finishedDisplaySeconds":100000}"#.utf8)
    #expect(try decoder.decode(DownloadsPreferences.self, from: huge).finishedDisplaySeconds == 60)
  }
}
