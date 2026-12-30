import Foundation
import NotchTestSupport
import Testing

@testable import PluginAIQuota

@MainActor
struct AIUsageModelTests {
  private func files(_ count: Int = 1) -> [String: AIUsageFakeSource.File] {
    var result: [String: AIUsageFakeSource.File] = [:]
    for index in 0..<count {
      result["f\(index)"] = aiUsageFile(
        modified: Int64(index),
        records: [
          aiUsageRecord("r\(index)", model: "claude-sonnet-4-5", uncached: 1_000, output: 100)
        ])
    }
    return result
  }

  private func tracking(_ settings: AIUsageSettings = AIUsageSettings()) -> AIUsageSettings {
    var settings = settings
    settings.tracksLocalUsage = true
    return settings
  }

  // MARK: Off by default

  @Test func nothingIsReadUntilTheUserTurnsTrackingOn() async throws {
    let fixture = try AIUsageFixture(files: files())
    let usage = try #require(fixture.usage)
    await settle()
    usage.viewAppeared()
    usage.refresh()
    usage.refreshPricesNow()
    await settle()

    #expect(usage.phase == .disabled)
    #expect(usage.report == nil)
    #expect(usage.summary.isEmpty)
    #expect(fixture.source.reads.isEmpty)
    #expect(fixture.cache.saves == 0)
    #expect(fixture.http.requests.isEmpty)
  }

  @Test func startingThePluginReadsNothingEvenWithTrackingOn() async throws {
    let fixture = try AIUsageFixture(settings: tracking(), files: files())
    await settle()

    #expect(fixture.usage?.phase == .idle)
    #expect(fixture.source.reads.isEmpty)
    #expect(fixture.http.requests.isEmpty)
  }

  @Test func turningTrackingOnScansAndShowsTheTotals() async throws {
    let fixture = try AIUsageFixture(files: files(2))
    try fixture.settings { $0.tracksLocalUsage = true }
    try await fixture.waitForReady()

    let usage = try #require(fixture.usage)
    #expect(usage.summary.totals.records == 2)
    #expect(usage.summary.totals.totalTokens == 2_200)
    #expect(usage.summary.models.map(\.model) == ["claude-sonnet-4-5"])
    #expect(fixture.http.requests.isEmpty)
  }

  @Test func turningTrackingOffForgetsEverythingThatWasRead() async throws {
    let fixture = try AIUsageFixture(files: files())
    try fixture.settings { $0.tracksLocalUsage = true }
    try await fixture.waitForReady()
    try fixture.settings { $0.tracksLocalUsage = false }
    try await waitUntil { fixture.cache.removals == 1 }

    let usage = try #require(fixture.usage)
    #expect(usage.phase == .disabled)
    #expect(usage.report == nil)
    #expect(usage.summary.isEmpty)
    #expect(fixture.cache.data == nil)
    usage.viewAppeared()
    usage.refresh()
    await settle()
    #expect(fixture.source.reads == ["f0"])
  }

  @Test func turningTrackingOffAndOnAgainAtOnceStillEndsWithData() async throws {
    let fixture = try AIUsageFixture(files: files())
    try fixture.settings { $0.tracksLocalUsage = true }
    try await fixture.waitForReady()
    try fixture.settings { $0.tracksLocalUsage = false }
    try fixture.settings { $0.tracksLocalUsage = true }
    try await waitUntil {
      fixture.usage?.phase == .ready && fixture.usage?.summary.isEmpty == false
    }
    await settle()

    // The wipe that "off" asked for ran before the new scan, not after it.
    #expect(fixture.usage?.summary.totals.records == 1)
    #expect(fixture.usage?.phase == .ready)
    #expect(fixture.cache.removals == 1)
  }

  @Test func anAliasEditedWhileScanningIsAppliedWhenTheScanEnds() async throws {
    var limits = UsageScanLimits.standard
    limits.maximumFilesPerCycle = 1
    let records = (0..<4).map { index in
      (
        "f\(index)",
        aiUsageFile(
          modified: Int64(index),
          records: [aiUsageRecord("r\(index)", model: "antigravity-m556", uncached: 1_000)])
      )
    }
    let fixture = try AIUsageFixture(
      settings: tracking(), files: Dictionary(uniqueKeysWithValues: records), limits: limits)
    let usage = try #require(fixture.usage)
    usage.refresh()
    try fixture.settings { $0.modelAliasText = "antigravity-m556 = gemini-2.5-pro" }
    try await fixture.waitForReady()
    try await waitUntil { usage.summary.models.first?.isUnpriced == false }

    #expect(usage.summary.totals.records == 4)
  }

  // MARK: Scanning

  @Test func openingTheTabScansOnlyWhenTheReportIsStale() async throws {
    let fixture = try AIUsageFixture(settings: tracking(), files: files())
    let usage = try #require(fixture.usage)
    usage.viewAppeared()
    try await fixture.waitForReady()
    #expect(fixture.source.reads == ["f0"])

    fixture.source.set("f0", aiUsageFile(size: 500, modified: 9, records: []))
    usage.viewAppeared()  // a fresh report: not scanned again
    await settle()
    #expect(fixture.source.reads == ["f0"])

    fixture.advance(AIUsageModel.staleAfter + 1)
    usage.viewAppeared()
    try await waitUntil { fixture.source.reads.count == 2 }
    try await fixture.waitForReady()
  }

  @Test func refreshScansAgainAtOnce() async throws {
    let fixture = try AIUsageFixture(settings: tracking(), files: files())
    let usage = try #require(fixture.usage)
    usage.refresh()
    try await fixture.waitForReady()

    fixture.source.set(
      "f0", aiUsageFile(size: 500, modified: 9, records: [aiUsageRecord("new", uncached: 7)]))
    usage.refresh()
    try await waitUntil { usage.summary.totals.totalTokens == 7 }
    try await fixture.waitForReady()
  }

  @Test func aBigHistoryIsReadInCappedPassesUntilItIsAllThere() async throws {
    var limits = UsageScanLimits.standard
    limits.maximumFilesPerCycle = 2
    let fixture = try AIUsageFixture(settings: tracking(), files: files(7), limits: limits)
    let usage = try #require(fixture.usage)
    usage.refresh()
    try await fixture.waitForReady()

    #expect(usage.summary.totals.records == 7)
    #expect(fixture.source.reads.count == 7)
    #expect(usage.report?.pendingFiles == 0)
  }

  @Test func aBrokenFileIsTriedOncePerRefreshNotOncePerPass() async throws {
    var seeded = files(3)
    var broken = aiUsageFile(modified: 99, records: [])
    broken.fails = true
    seeded["broken"] = broken
    var limits = UsageScanLimits.standard
    limits.maximumFilesPerCycle = 1
    let fixture = try AIUsageFixture(settings: tracking(), files: seeded, limits: limits)
    let usage = try #require(fixture.usage)
    usage.refresh()
    try await fixture.waitForReady()

    #expect(fixture.source.reads.filter { $0 == "broken" }.count == 1)
    #expect(usage.report?.failedFiles == 1)
    #expect(usage.summary.totals.records == 3)

    usage.refresh()  // a new refresh tries it again
    try await waitUntil { fixture.source.reads.filter { $0 == "broken" }.count == 2 }
    try await fixture.waitForReady()
    #expect(fixture.source.reads.filter { $0 == "broken" }.count == 2)
  }

  @Test func shuttingDownDropsWhatIsInFlight() async throws {
    let fixture = try AIUsageFixture(settings: tracking(), files: files())
    let usage = try #require(fixture.usage)
    usage.refresh()
    usage.shutDown()
    await settle()
    await settle()

    #expect(usage.report == nil)
    #expect(usage.phase != .ready)
    usage.refresh()
    usage.viewAppeared()
    await settle()
    #expect(!usage.isScanning)
  }

  @Test func disablingThePluginStopsTheScanTask() async throws {
    let fixture = try AIUsageFixture(settings: tracking(), files: files())
    let usage = try #require(fixture.usage)
    usage.refresh()
    fixture.hub.plugins.setEnabled(false, for: AIQuotaPlugin.manifest.id)
    await settle()
    #expect(fixture.model == nil)
    #expect(usage.report == nil || usage.phase != .scanning)
    #expect(!usage.isScanning)
  }

  // MARK: What is shown

  @Test func thePeriodAndTheSourceFilterChangeTheSummaryWithoutAScan() async throws {
    var seeded = files()
    seeded["old"] = aiUsageFile(
      records: [
        aiUsageRecord("old", at: aiUsageNow.addingTimeInterval(-20 * 86_400), uncached: 500)
      ])
    let fixture = try AIUsageFixture(settings: tracking(), files: seeded)
    let usage = try #require(fixture.usage)
    usage.refresh()
    try await fixture.waitForReady()
    let reads = fixture.source.reads.count

    usage.period = .week
    #expect(usage.summary.totals.totalTokens == 1_100)
    usage.period = .month
    #expect(usage.summary.totals.totalTokens == 1_600)
    usage.period = .today
    #expect(usage.summary.days.count == 1)
    usage.sourceFilter = .antigravity
    #expect(usage.summary.totals.totalTokens == 1_100)
    #expect(fixture.source.reads.count == reads)
  }

  @Test func anAliasPricesAModelWithoutAScan() async throws {
    let records = [aiUsageRecord("1", model: "antigravity-m556", uncached: 1_000)]
    let fixture = try AIUsageFixture(
      settings: tracking(), files: ["a": aiUsageFile(records: records)])
    let usage = try #require(fixture.usage)
    usage.refresh()
    try await fixture.waitForReady()
    #expect(usage.summary.models.first?.isUnpriced == true)
    #expect(usage.summary.totals.costUsd == 0)

    try fixture.settings { $0.modelAliasText = "antigravity-m556 = gemini-2.5-pro" }
    try await waitUntil { usage.summary.models.first?.isUnpriced == false }
    #expect(abs(usage.summary.totals.costUsd - 1_000 * 1.25e-6) < 1e-12)
    #expect(fixture.source.reads.count == 1)
  }

  @Test func changingAnAliasBeforeAnyScanDoesNotMakeAnEmptyReportLookFresh() async throws {
    let fixture = try AIUsageFixture(settings: tracking(), files: files())
    let usage = try #require(fixture.usage)
    try fixture.settings { $0.modelAliasText = "a = b" }
    await settle()
    #expect(usage.report == nil)

    usage.viewAppeared()  // not mistaken for a report that is only seconds old
    try await fixture.waitForReady()
    #expect(fixture.source.reads == ["f0"])
  }

  @Test func rebuildingFromTheCacheKeepsTheTimeOfTheLastScan() async throws {
    let fixture = try AIUsageFixture(settings: tracking(), files: files())
    let usage = try #require(fixture.usage)
    usage.refresh()
    try await fixture.waitForReady()
    let scanned = try #require(usage.report?.generatedAt)

    fixture.advance(600)
    try fixture.settings { $0.modelAliasText = "a = b" }
    try await waitUntil { usage.report?.aggregation.buckets.isEmpty == false }
    await settle()
    #expect(usage.report?.generatedAt == scanned)
    #expect(usage.report?.sourceStatus == [.antigravity: .ready])
  }

  @Test func theRetentionChangesTheWindowWithoutAScan() async throws {
    let records = [
      aiUsageRecord("1", uncached: 10),
      aiUsageRecord("2", at: aiUsageNow.addingTimeInterval(-40 * 86_400), uncached: 100),
    ]
    var settings = tracking()
    settings.retentionDays = 30
    let fixture = try AIUsageFixture(
      settings: settings, files: ["a": aiUsageFile(records: records)])
    let usage = try #require(fixture.usage)
    usage.period = .quarter
    usage.refresh()
    try await fixture.waitForReady()
    #expect(usage.summary.totals.totalTokens == 10)

    try fixture.settings { $0.retentionDays = 92 }
    try await waitUntil { usage.summary.totals.totalTokens == 110 }
    #expect(fixture.source.reads.count == 1)
  }

  @Test func emptyStatesExplainThemselves() async throws {
    let fixture = try AIUsageFixture(settings: tracking(), files: ["a": aiUsageFile()])
    let usage = try #require(fixture.usage)
    #expect(usage.emptyReason == nil)  // nothing read yet
    usage.refresh()
    try await fixture.waitForReady()
    #expect(usage.emptyReason == L10n.string("No usage in this period."))

    fixture.source.setError(.notInstalled)
    usage.refresh()
    try await waitUntil {
      usage.report?.sourceStatus[.antigravity] == .notInstalled && usage.phase == .ready
    }
    #expect(usage.emptyReason == L10n.string("No supported AI tool was found on this Mac."))

    fixture.source.setError(.accessDenied)
    usage.refresh()
    try await waitUntil {
      usage.report?.sourceStatus[.antigravity] == .accessDenied && usage.phase == .ready
    }
    #expect(
      usage.emptyReason == L10n.string("Notch Hub cannot read the data folder of an AI tool."))
    #expect(usage.problem == L10n.format("%@ cannot be read: access denied.", "Antigravity"))

    fixture.source.setError(.unreadable)
    usage.refresh()
    try await waitUntil {
      usage.report?.sourceStatus[.antigravity] == .unreadable && usage.phase == .ready
    }
    #expect(usage.problem == L10n.format("%@ could not be read just now.", "Antigravity"))
  }

  @Test func thereIsNoProblemWhileEverythingReads() async throws {
    let fixture = try AIUsageFixture(settings: tracking(), files: files())
    fixture.usage?.refresh()
    try await fixture.waitForReady()
    #expect(fixture.usage?.problem == nil)
    #expect(fixture.usage?.emptyReason == nil)
  }

  // MARK: Prices

  @Test func pricesAreNotFetchedUnlessTheUserAllowedIt() async throws {
    let fixture = try AIUsageFixture(settings: tracking(), files: files())
    fixture.usage?.refresh()
    try await fixture.waitForReady()
    fixture.usage?.refreshPricesNow()
    await settle()
    #expect(fixture.http.requests.isEmpty)
    #expect(fixture.usage?.report?.priceSource.hasPrefix("bundled") == true)
  }

  @Test func allowingOnlinePricesFetchesOnceAndRemembersIt() async throws {
    let fixture = try AIUsageFixture(settings: tracking(), files: files())
    try fixture.settings { $0.refreshesPricesOnline = true }
    try await waitUntil { fixture.http.requests.count == 1 }
    try await fixture.waitForReady()
    let usage = try #require(fixture.usage)
    #expect(usage.priceNotice == L10n.string("Prices refreshed."))
    #expect(usage.report?.priceSource.hasPrefix("refreshed") == true)

    usage.refresh()  // the table is fresh: no second download
    try await fixture.waitForReady()
    await settle()
    #expect(fixture.http.requests.count == 1)

    fixture.advance(AIUsageModel.priceStaleAfter + 60)
    usage.refresh()
    try await waitUntil { fixture.http.requests.count == 2 }
    try await fixture.waitForReady()
  }

  @Test func aFailedPriceRefreshStillScansWithTheOldPrices() async throws {
    let http = AIUsageStubHTTP { .init(status: 503) }
    var settings = tracking()
    settings.refreshesPricesOnline = true
    let fixture = try AIUsageFixture(settings: settings, files: files(), http: http)
    let usage = try #require(fixture.usage)
    usage.refresh()
    try await fixture.waitForReady()

    #expect(usage.priceNotice == UsagePriceRefreshError.rejected.description)
    #expect(usage.summary.totals.records == 1)
    #expect(usage.report?.priceSource.hasPrefix("bundled") == true)
  }

  @Test func theRefreshPricesButtonDownloadsAgainOnRequest() async throws {
    var settings = tracking()
    settings.refreshesPricesOnline = true
    let fixture = try AIUsageFixture(settings: settings, files: files())
    let usage = try #require(fixture.usage)
    usage.refreshPricesNow()
    try await waitUntil { fixture.http.requests.count == 1 }
    try await fixture.waitForReady()
    usage.refreshPricesNow()
    try await waitUntil { fixture.http.requests.count == 2 }
    try await fixture.waitForReady()
  }
}
