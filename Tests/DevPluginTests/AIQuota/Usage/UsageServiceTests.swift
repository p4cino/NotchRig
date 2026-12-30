import Foundation
import Testing

@testable import PluginAIQuota

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

@Suite("UsageService")
struct UsageServiceTests {
  private func service(
    _ source: AIUsageFakeSource = AIUsageFakeSource(),
    cache: AIUsageMemoryStore = AIUsageMemoryStore(),
    prices: AIUsageMemoryStore = AIUsageMemoryStore(), http: AIUsageStubHTTP = AIUsageStubHTTP(),
    limits: UsageScanLimits = .standard
  ) -> UsageService {
    UsageService(
      sources: [source], cacheStore: cache, priceStore: prices, http: http, limits: limits)
  }

  private func scan(_ service: UsageService, _ settings: AIUsageSettings = AIUsageSettings())
    async throws -> UsageReport
  {
    try await service.scan(settings: settings, now: aiUsageNow, calendar: aiUsageCalendar())
  }

  // MARK: Scan

  @Test func aScanBuildsTheReportAndSavesTheCache() async throws {
    let cache = AIUsageMemoryStore()
    let source = AIUsageFakeSource(files: [
      "a": aiUsageFile(records: [aiUsageRecord("1", uncached: 1_000, output: 10)])
    ])
    let report = try await scan(service(source, cache: cache))

    #expect(report.sourceStatus == [.antigravity: .ready])
    #expect(report.aggregation.buckets.count == 1)
    #expect(report.pendingFiles == 0)
    #expect(report.priceSource == "bundled " + BundledPriceSnapshot.date)
    #expect(report.pricesRefreshedAt == nil)
    #expect(cache.saves == 1)
  }

  @Test func theSecondScanReadsNothingAndSavesNothing() async throws {
    let cache = AIUsageMemoryStore()
    let source = AIUsageFakeSource(files: [
      "a": aiUsageFile(records: [aiUsageRecord("1", uncached: 5)])
    ])
    let service = service(source, cache: cache)
    _ = try await scan(service)
    let report = try await scan(service)

    #expect(source.reads == ["a"])
    #expect(cache.saves == 1)
    #expect(report.aggregation.buckets.count == 1)
  }

  @Test func aNewServiceStartsFromTheSavedCache() async throws {
    let cache = AIUsageMemoryStore()
    let source = AIUsageFakeSource(files: [
      "a": aiUsageFile(records: [aiUsageRecord("1", uncached: 5)])
    ])
    _ = try await scan(service(source, cache: cache))
    let second = try await scan(service(source, cache: cache))

    #expect(source.reads == ["a"])
    #expect(second.aggregation.buckets.values.first?.uncachedInput == 5)
  }

  @Test func aSourceThatIsNotInstalledIsReportedAndForgotten() async throws {
    let source = AIUsageFakeSource(files: [
      "a": aiUsageFile(records: [aiUsageRecord("1", uncached: 5)])
    ])
    let service = service(source)
    _ = try await scan(service)
    source.setError(.notInstalled)
    let report = try await scan(service)

    #expect(report.sourceStatus == [.antigravity: .notInstalled])
    #expect(report.aggregation.buckets.isEmpty)
  }

  @Test func aSourceThatCannotBeReadKeepsItsDataAndSaysWhy() async throws {
    let source = AIUsageFakeSource(files: [
      "a": aiUsageFile(records: [aiUsageRecord("1", uncached: 5)])
    ])
    let service = service(source)
    _ = try await scan(service)
    source.setError(.accessDenied)
    #expect(try await scan(service).sourceStatus == [.antigravity: .accessDenied])
    source.setError(.unreadable)
    let report = try await scan(service)
    #expect(report.sourceStatus == [.antigravity: .unreadable])
    #expect(report.aggregation.buckets.count == 1)
  }

  @Test func pendingFilesAreReportedSoTheCallerScansAgain() async throws {
    var files: [String: AIUsageFakeSource.File] = [:]
    for index in 0..<5 {
      files["f\(index)"] = aiUsageFile(
        modified: Int64(index), records: [aiUsageRecord("r\(index)", uncached: 1)])
    }
    var limits = UsageScanLimits.standard
    limits.maximumFilesPerCycle = 2
    let service = service(AIUsageFakeSource(files: files), limits: limits)

    var report = try await scan(service)
    #expect(report.pendingFiles == 3)
    report = try await scan(service)
    #expect(report.pendingFiles == 1)
    report = try await scan(service)
    #expect(report.pendingFiles == 0)
    #expect(report.aggregation.buckets.values.reduce(0) { $0 + $1.records } == 5)
  }

  @Test func recordsOlderThanTheLongestRetentionAreNeverKept() async throws {
    let ancient = aiUsageNow.addingTimeInterval(-Double(UsageService.storedDays + 5) * 86_400)
    let source = AIUsageFakeSource(files: [
      "a": aiUsageFile(records: [
        aiUsageRecord("old", at: ancient, uncached: 1), aiUsageRecord("new", uncached: 1),
      ])
    ])
    let cache = AIUsageMemoryStore()
    _ = try await scan(service(source, cache: cache))
    let stored = UsageScanCache.decode(try #require(cache.data))
    #expect(stored.allRecords.map(\.id) == ["new"])
  }

  @Test func aFailingFileIsTriedOncePerScanNotOncePerPass() async throws {
    var files: [String: AIUsageFakeSource.File] = [
      "good": aiUsageFile(modified: 1, records: [aiUsageRecord("ok", uncached: 1)])
    ]
    var broken = aiUsageFile(modified: 9, records: [])
    broken.fails = true
    files["broken"] = broken
    var limits = UsageScanLimits.standard
    limits.maximumFilesPerCycle = 1
    let source = AIUsageFakeSource(files: files)
    let service = service(source, limits: limits)

    var report = try await service.scan(
      settings: AIUsageSettings(), now: aiUsageNow, calendar: aiUsageCalendar(), newScan: true)
    #expect(report.pendingFiles == 1)
    report = try await service.scan(
      settings: AIUsageSettings(), now: aiUsageNow, calendar: aiUsageCalendar(), newScan: false)
    #expect(report.pendingFiles == 0)
    #expect(report.failedFiles == 1)
    report = try await service.scan(
      settings: AIUsageSettings(), now: aiUsageNow, calendar: aiUsageCalendar(), newScan: false)
    #expect(source.reads == ["broken", "good"])

    // A new scan tries it again.
    _ = try await service.scan(
      settings: AIUsageSettings(), now: aiUsageNow, calendar: aiUsageCalendar(), newScan: true)
    #expect(source.reads == ["broken", "good", "broken"])
  }

  @Test func theCacheIsWrittenWhenAScanIsCompleteNotAfterEveryCappedPass() async throws {
    var files: [String: AIUsageFakeSource.File] = [:]
    for index in 0..<4 {
      files["f\(index)"] = aiUsageFile(
        modified: Int64(index), records: [aiUsageRecord("r\(index)", uncached: 1)])
    }
    var limits = UsageScanLimits.standard
    limits.maximumFilesPerCycle = 1
    let cache = AIUsageMemoryStore()
    let service = service(AIUsageFakeSource(files: files), cache: cache, limits: limits)

    for pass in 0..<4 {
      _ = try await service.scan(
        settings: AIUsageSettings(), now: aiUsageNow, calendar: aiUsageCalendar(),
        newScan: pass == 0)
      #expect(cache.saves == (pass == 3 ? 1 : 0), "pass \(pass)")
    }
    #expect(UsageScanCache.decode(try #require(cache.data)).allRecords.count == 4)
  }

  @Test func aCacheThatCouldNotBeWrittenIsWrittenAgainNextTime() async throws {
    let cache = AIUsageMemoryStore()
    cache.failNextSaves(1)
    let source = AIUsageFakeSource(files: [
      "a": aiUsageFile(records: [aiUsageRecord("1", uncached: 1)])
    ])
    let service = service(source, cache: cache)

    _ = try await scan(service)
    #expect(cache.attempts == 1)
    #expect(cache.saves == 0)
    _ = try await scan(service)  // nothing changed on disk, but the write is still owed
    #expect(cache.attempts == 2)
    #expect(cache.saves == 1)
    _ = try await scan(service)
    #expect(cache.attempts == 2)
  }

  @Test func aCancelledScanThrows() async {
    let source = AIUsageFakeSource(files: ["a": aiUsageFile()])
    let service = service(source)
    let task = Task { () -> UsageReport in
      withUnsafeCurrentTask { $0?.cancel() }
      return try await service.scan(
        settings: AIUsageSettings(), now: aiUsageNow, calendar: aiUsageCalendar())
    }
    await #expect(throws: CancellationError.self) { try await task.value }
  }

  @Test func resetForgetsTheCacheAndRereadsTheFiles() async throws {
    let cache = AIUsageMemoryStore()
    let source = AIUsageFakeSource(files: [
      "a": aiUsageFile(records: [aiUsageRecord("1", uncached: 5)])
    ])
    let service = service(source, cache: cache)
    _ = try await scan(service)
    await service.reset()
    #expect(cache.removals == 1)
    #expect(cache.data == nil)
    _ = try await scan(service)
    #expect(source.reads == ["a", "a"])
  }

  @Test func theReportFollowsAChangedAliasWithoutReadingAnyFile() async throws {
    let source = AIUsageFakeSource(files: [
      "a": aiUsageFile(records: [aiUsageRecord("1", model: "antigravity-m556", uncached: 1_000)])
    ])
    let service = service(source)
    var settings = AIUsageSettings()
    #expect(
      try await scan(service, settings).aggregation.buckets.values.first?.isFullyUnpriced == true)

    settings.modelAliasText = "antigravity-m556 = gemini-2.5-pro"
    let report = await service.report(
      settings: settings, now: aiUsageNow, calendar: aiUsageCalendar())
    #expect(report.aggregation.buckets.values.first?.isFullyUnpriced == false)
    #expect(source.reads == ["a"])
  }

  @Test func theRetentionSettingChangesWhatIsShownNotWhatIsStored() async throws {
    let old = aiUsageNow.addingTimeInterval(-40 * 86_400)
    let source = AIUsageFakeSource(files: [
      "a": aiUsageFile(records: [
        aiUsageRecord("old", at: old, uncached: 1), aiUsageRecord("new", uncached: 1),
      ])
    ])
    let service = service(source)
    var settings = AIUsageSettings()
    settings.retentionDays = 30
    #expect(try await scan(service, settings).aggregation.buckets.count == 1)
    settings.retentionDays = 92
    let report = await service.report(
      settings: settings, now: aiUsageNow, calendar: aiUsageCalendar())
    #expect(report.aggregation.buckets.count == 2)
  }

  // MARK: Prices

  @Test func scanningNeverTouchesTheNetwork() async throws {
    let http = AIUsageStubHTTP()
    var settings = AIUsageSettings()
    settings.refreshesPricesOnline = true
    _ = try await scan(
      service(AIUsageFakeSource(files: ["a": aiUsageFile()]), http: http), settings)
    #expect(http.requests.isEmpty)
  }

  @Test func aRefreshFetchesOnlyThePublicTableOverHTTPS() async throws {
    let http = AIUsageStubHTTP { .init(body: aiUsageLiteLLMBody()) }
    let service = service(http: http)
    try await service.refreshPrices(now: aiUsageNow)

    let request = try #require(http.requests.first)
    #expect(
      request.url?.absoluteString
        == "https://raw.githubusercontent.com/BerriAI/litellm/main/model_prices_and_context_window.json"
    )
    #expect(request.httpMethod == "GET")
    #expect(request.value(forHTTPHeaderField: "User-Agent") == "NotchRig")
    #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
    #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
    #expect(request.httpBody == nil)
    #expect(http.maxBytes == [UsageService.maximumPriceTableBytes])
  }

  @Test func aRefreshedTableIsUsedAndRemembered() async throws {
    let prices = AIUsageMemoryStore()
    let http = AIUsageStubHTTP { .init(body: aiUsageLiteLLMBody()) }
    let source = AIUsageFakeSource(files: [
      "a": aiUsageFile(records: [aiUsageRecord("1", model: "claude-test-model", uncached: 1_000)])
    ])
    let first = service(source, prices: prices, http: http)
    #expect(try await scan(first).aggregation.buckets.values.first?.isFullyUnpriced == true)

    try await first.refreshPrices(now: aiUsageNow)
    var report = await first.report(
      settings: AIUsageSettings(), now: aiUsageNow, calendar: aiUsageCalendar())
    #expect(abs((report.aggregation.buckets.values.first?.costUsd ?? 0) - 1_000 * 7e-6) < 1e-12)
    #expect(report.priceSource == "refreshed 2026-12-23")
    #expect(report.pricesRefreshedAt == aiUsageNow)

    // A new service, as after a restart, starts from the saved table without any request.
    let silent = AIUsageStubHTTP()
    report = try await scan(service(source, prices: prices, http: silent))
    #expect(report.priceSource == "refreshed 2026-12-23")
    #expect(report.pricesRefreshedAt == aiUsageNow)
    #expect(silent.requests.isEmpty)
  }

  @Test func aRefreshedTableLayersOverTheBundledOneInsteadOfReplacingIt() async throws {
    let http = AIUsageStubHTTP { .init(body: aiUsageLiteLLMBody()) }
    let source = AIUsageFakeSource(files: [
      "a": aiUsageFile(
        records: [
          aiUsageRecord("1", model: "claude-test-model", uncached: 1_000),
          aiUsageRecord("2", model: "claude-sonnet-4-5", uncached: 1_000),
        ])
    ])
    let service = service(source, http: http)
    try await service.refreshPrices(now: aiUsageNow)
    let report = await service.report(
      settings: AIUsageSettings(), now: aiUsageNow, calendar: aiUsageCalendar())

    // The downloaded table has no Claude Sonnet, but the bundled one still prices it.
    #expect(report.aggregation.buckets.values.allSatisfy { !$0.hasUnpriced })
  }

  private struct StoredPricesFixture: Codable {
    var version = 1
    var fetchedAt: Int
    var models: [String: ModelPrice]
  }

  private func storedPrices(fetchedAt: Date, sonnetInput: Double) throws -> AIUsageMemoryStore {
    var models: [String: ModelPrice] = [:]
    for index in 0..<60 { models["m\(index)"] = ModelPrice(input: 1e-6, output: 1e-6) }
    models["claude-sonnet-4-5"] = ModelPrice(input: sonnetInput, output: 1e-6)
    return AIUsageMemoryStore(
      try JSONEncoder().encode(
        StoredPricesFixture(fetchedAt: Int(fetchedAt.timeIntervalSince1970), models: models)))
  }

  @Test func whenTheBundledSnapshotIsNewerThanTheDownloadTheBundledPriceWins() async throws {
    let source = AIUsageFakeSource(files: [
      "a": aiUsageFile(records: [aiUsageRecord("1", model: "claude-sonnet-4-5", uncached: 1_000)])
    ])
    // A download made years before the snapshot.
    let prices = try storedPrices(fetchedAt: aiUsageDate(2020, 1, 1), sonnetInput: 123e-6)
    let report = try await scan(service(source, prices: prices))
    let bundled = try #require(ModelPriceTable.bundled().models["claude-sonnet-4-5"])
    #expect(
      abs((report.aggregation.buckets.values.first?.costUsd ?? 0) - 1_000 * bundled.input) < 1e-12)
  }

  @Test func whenTheDownloadIsNewerThanTheBundledSnapshotTheDownloadedPriceWins() async throws {
    let source = AIUsageFakeSource(files: [
      "a": aiUsageFile(records: [aiUsageRecord("1", model: "claude-sonnet-4-5", uncached: 1_000)])
    ])
    let prices = try storedPrices(fetchedAt: aiUsageDate(2099, 1, 1), sonnetInput: 123e-6)
    let report = try await scan(service(source, prices: prices))
    #expect(abs((report.aggregation.buckets.values.first?.costUsd ?? 0) - 1_000 * 123e-6) < 1e-12)
  }

  @Test func aNonOKAnswerIsRejected() async {
    let http = AIUsageStubHTTP { .init(status: 404, body: aiUsageLiteLLMBody()) }
    await #expect(throws: UsagePriceRefreshError.rejected) {
      try await service(http: http).refreshPrices(now: aiUsageNow)
    }
  }

  @Test func aTransportErrorIsOffline() async {
    let http = AIUsageStubHTTP { .init(error: URLError(.notConnectedToInternet)) }
    await #expect(throws: UsagePriceRefreshError.offline) {
      try await service(http: http).refreshPrices(now: aiUsageNow)
    }
  }

  @Test func aTooLargeAnswerIsRejected() async {
    let http = AIUsageStubHTTP { .init(error: QuotaError.responseTooLarge) }
    await #expect(throws: UsagePriceRefreshError.tooLarge) {
      try await service(http: http).refreshPrices(now: aiUsageNow)
    }
  }

  @Test(arguments: ["not json", "[]", "{}", "{\"a\":{\"litellm_provider\":\"openai\"}}"])
  func aBadTableIsRejectedAndNothingIsKept(body: String) async throws {
    let prices = AIUsageMemoryStore()
    let http = AIUsageStubHTTP { .init(body: Data(body.utf8)) }
    await #expect(throws: UsagePriceRefreshError.invalidTable) {
      try await service(prices: prices, http: http).refreshPrices(now: aiUsageNow)
    }
    #expect(prices.saves == 0)
  }

  @Test func aTableThatIsTooSmallToBeTheRealOneIsRejected() async {
    let http = AIUsageStubHTTP { .init(body: aiUsageLiteLLMBody(count: 3)) }
    await #expect(throws: UsagePriceRefreshError.invalidTable) {
      try await service(http: http).refreshPrices(now: aiUsageNow)
    }
  }

  @Test func aFailedRefreshKeepsTheBundledPrices() async throws {
    let http = AIUsageStubHTTP { .init(status: 500) }
    let service = service(http: http)
    _ = try? await service.refreshPrices(now: aiUsageNow)
    let report = await service.report(
      settings: AIUsageSettings(), now: aiUsageNow, calendar: aiUsageCalendar())
    #expect(report.priceSource == "bundled " + BundledPriceSnapshot.date)
  }

  @Test func aDamagedSavedTableFallsBackToTheBundledOne() async throws {
    let prices = AIUsageMemoryStore(Data("{\"version\":1,\"fetchedAt\":1,\"models\":{}}".utf8))
    let report = try await scan(service(prices: prices))
    #expect(report.priceSource.hasPrefix("bundled"))
    let garbage = AIUsageMemoryStore(Data("garbage".utf8))
    #expect(try await scan(service(prices: garbage)).priceSource.hasPrefix("bundled"))
  }

  @Test func aSavedTableWithInsanePricesLosesThoseEntries() async throws {
    var models: [String: ModelPrice] = [:]
    for index in 0..<60 { models["m\(index)"] = ModelPrice(input: 1e-6, output: 1e-6) }
    models["bad"] = ModelPrice(input: 5_000, output: 1)
    models["claude-sonnet-4-5"] = ModelPrice(input: -1, output: 1)
    struct Stored: Codable {
      var version = 1
      var fetchedAt = 1
      var models: [String: ModelPrice]
    }
    let prices = AIUsageMemoryStore(try JSONEncoder().encode(Stored(models: models)))
    let source = AIUsageFakeSource(files: [
      "a": aiUsageFile(records: [
        aiUsageRecord("1", model: "bad", uncached: 10),
        aiUsageRecord("2", model: "m1", uncached: 10),
      ])
    ])
    let report = try await scan(service(source, prices: prices))
    let bad = report.aggregation.buckets.first { $0.key.model == "bad" }?.value
    let good = report.aggregation.buckets.first { $0.key.model == "m1" }?.value
    #expect(bad?.isFullyUnpriced == true)
    #expect(good?.isFullyUnpriced == false)
  }
}
