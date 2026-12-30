import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// Where the cache and the downloaded prices are kept. The real one is a file in Application
/// Support; tests keep them in memory.
protocol UsageDataStore: Sendable {
  func load() -> Data?
  /// Whether the data is on disk now. A `false` is retried at the next opportunity.
  @discardableResult
  func save(_ data: Data) -> Bool
  func remove()
}

enum UsageSourceStatus: Equatable, Sendable {
  case ready
  /// The tool has no data folder on this Mac.
  case notInstalled
  case accessDenied
  case unreadable
}

/// Why a price refresh failed. The texts are safe to show: they never echo the response.
enum UsagePriceRefreshError: Error, Equatable, Sendable, CustomStringConvertible {
  case offline
  case rejected
  case tooLarge
  case invalidTable

  var description: String {
    switch self {
    case .offline: L10n.string("The price table could not be downloaded.")
    case .rejected: L10n.string("The server did not return the price table.")
    case .tooLarge: L10n.string("The price table is larger than expected, so it was ignored.")
    case .invalidTable:
      L10n.string("The downloaded price table is not valid, so it was ignored.")
    }
  }
}

/// Everything the interface shows, computed off the main actor.
struct UsageReport: Equatable, Sendable {
  var aggregation = UsageAggregation()
  var generatedAt = Date(timeIntervalSince1970: 0)
  var sourceStatus: [UsageSourceID: UsageSourceStatus] = [:]
  /// Changed files this pass did not get to. A positive number means "scan again".
  var pendingFiles = 0
  var failedFiles = 0
  var skippedRecords = 0
  /// Where the prices come from, for example `bundled 2026-12-29`.
  var priceSource = ""
  var pricesAreRefreshed: Bool { priceSource.hasPrefix("refreshed") }
  /// The date part of `priceSource`.
  var priceDate: String { String(priceSource.drop { $0 != " " }.dropFirst()) }
  /// When the table was last downloaded. `nil` while the bundled snapshot is in use.
  var pricesRefreshedAt: Date?
}

/// Reads the sources, keeps the cache and the price table, and builds the report.
///
/// An actor, so it never runs on the main actor: a scan blocks on file and database reads. The
/// cache is loaded when first needed, which is when the user first asks for statistics.
actor UsageService {
  /// The public table, and the only host this service talks to.
  static let priceTableURL = URL(
    string:
      "https://raw.githubusercontent.com/BerriAI/litellm/main/model_prices_and_context_window.json"
  )!
  static let priceTableHost = "raw.githubusercontent.com"
  /// The table is about 7 MB today. Twice that is still a table; more is not what is expected.
  static let maximumPriceTableBytes = 16 * 1_048_576
  /// A table with fewer models than this is not the LiteLLM table.
  static let minimumPriceModels = 50
  /// Records older than this are never needed: it is the longest retention.
  static let storedDays = 400

  private struct StoredPrices: Codable {
    var version = 1
    var fetchedAt: Int
    var models: [String: ModelPrice]
  }

  private let sources: [any UsageSource]
  private let cacheStore: any UsageDataStore
  private let priceStore: any UsageDataStore
  private let http: any QuotaHTTPClient
  private let limits: UsageScanLimits
  private var cache: UsageScanCache?
  private var table: ModelPriceTable?
  private var priceSource = ""
  private var priceRefreshedAt: Date?
  /// Files that failed in the current scan, by source: see `UsageScanner.scan`.
  private var failures: [UsageSourceID: [String: UsageFileFingerprint]] = [:]
  /// The cache has changes that are not on disk yet.
  private var isDirty = false
  private var passesSinceSave = 0
  /// Writing a big cache after every capped pass of a first scan would rewrite it many times.
  static let passesBetweenSaves = 10

  init(
    sources: [any UsageSource], cacheStore: any UsageDataStore, priceStore: any UsageDataStore,
    http: any QuotaHTTPClient, limits: UsageScanLimits = .standard
  ) {
    self.sources = sources
    self.cacheStore = cacheStore
    self.priceStore = priceStore
    self.http = http
    self.limits = limits
  }

  /// One capped pass over every source, then the report. The caller repeats it while
  /// `pendingFiles` is positive, with `newScan` false after the first pass: a file that failed is
  /// then not tried again until the next scan.
  func scan(
    settings: AIUsageSettings, now: Date, calendar: Calendar, newScan: Bool = true
  ) throws -> UsageReport {
    if newScan { failures = [:] }
    var cache = loadedCache()
    var status: [UsageSourceID: UsageSourceStatus] = [:]
    var pending = 0
    var failed = 0
    for source in sources {
      try Task.checkCancellation()
      do {
        var failedBefore = failures[source.id] ?? [:]
        let outcome = try UsageScanner.scan(
          source, cache: &cache, limits: limits, failures: &failedBefore)
        failures[source.id] = failedBefore
        if outcome.read > 0 || outcome.dropped > 0 { isDirty = true }
        status[source.id] = .ready
        pending += outcome.pending
        failed += outcome.failed
      } catch UsageSourceError.notInstalled {
        if !cache.entries(of: source.id).isEmpty { isDirty = true }
        cache.removeAll(of: source.id)
        status[source.id] = .notInstalled
      } catch UsageSourceError.accessDenied {
        status[source.id] = .accessDenied
      } catch {
        status[source.id] = .unreadable
      }
    }
    let oldest = now.addingTimeInterval(-TimeInterval(Self.storedDays) * 86_400)
    cache.retainRecords { $0.date >= oldest }
    UsageScanner.enforceRecordLimit(&cache, limit: limits.maximumStoredRecords, now: now)
    self.cache = cache
    passesSinceSave += 1
    if pending == 0 || passesSinceSave >= Self.passesBetweenSaves { persist() }
    var report = makeReport(settings: settings, now: now, calendar: calendar)
    report.sourceStatus = status
    report.pendingFiles = pending
    report.failedFiles = failed
    try Task.checkCancellation()
    return report
  }

  /// The report from what is already cached, without reading any file. For a changed alias or
  /// retention, and for a refreshed table.
  func report(settings: AIUsageSettings, now: Date, calendar: Calendar) -> UsageReport {
    makeReport(settings: settings, now: now, calendar: calendar)
  }

  /// Forgets everything read so far. The files are read again on the next scan.
  func reset() {
    failures = [:]
    cache = UsageScanCache()
    isDirty = false
    passesSinceSave = 0
    cacheStore.remove()
  }

  /// Downloads the public LiteLLM table, validates it, and keeps it for the next reports.
  func refreshPrices(now: Date) async throws {
    guard QuotaHTTPSession.isAllowed(Self.priceTableURL, host: Self.priceTableHost) else {
      throw UsagePriceRefreshError.rejected
    }
    var request = URLRequest(url: Self.priceTableURL)
    request.httpMethod = "GET"
    request.setValue("NotchHub", forHTTPHeaderField: "User-Agent")
    request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
    let data: Data
    let response: HTTPURLResponse
    do {
      (data, response) = try await http.send(request, maxBytes: Self.maximumPriceTableBytes)
    } catch is CancellationError {
      throw CancellationError()
    } catch let error as URLError where error.code == .cancelled {
      throw CancellationError()
    } catch QuotaError.responseTooLarge {
      throw UsagePriceRefreshError.tooLarge
    } catch {
      throw UsagePriceRefreshError.offline
    }
    try Task.checkCancellation()
    guard response.statusCode == 200 else { throw UsagePriceRefreshError.rejected }
    guard data.count <= Self.maximumPriceTableBytes else { throw UsagePriceRefreshError.tooLarge }
    guard let parsed = try? ModelPriceTable.parse(litellm: data),
      parsed.models.count >= Self.minimumPriceModels
    else { throw UsagePriceRefreshError.invalidTable }
    let stored = StoredPrices(fetchedAt: Int(now.timeIntervalSince1970), models: parsed.models)
    if let encoded = try? JSONEncoder().encode(stored) { _ = priceStore.save(encoded) }
    table = Self.layered(refreshed: parsed.models, fetched: now)
    priceSource = "refreshed " + Self.day(now)
    priceRefreshedAt = now
  }

  // MARK: Private

  private func loadedCache() -> UsageScanCache {
    if let cache { return cache }
    let loaded = cacheStore.load().map(UsageScanCache.decode) ?? UsageScanCache()
    cache = loaded
    return loaded
  }

  /// Writes the cache if it changed since the last write.
  private func persist() {
    passesSinceSave = 0
    guard isDirty, let cache else { return }
    if let data = cache.encoded(), cacheStore.save(data) { isDirty = false }
  }

  private func loadedTable() -> ModelPriceTable {
    if let table { return table }
    if let data = priceStore.load(),
      let stored = try? JSONDecoder().decode(StoredPrices.self, from: data), stored.version == 1,
      stored.models.count >= Self.minimumPriceModels
    {
      let fetched = Date(timeIntervalSince1970: TimeInterval(stored.fetchedAt))
      let table = Self.layered(
        refreshed: stored.models.filter { $0.value.isSane }, fetched: fetched)
      self.table = table
      priceSource = "refreshed " + Self.day(fetched)
      priceRefreshedAt = fetched
      return table
    }
    let bundled = ModelPriceTable.bundled()
    table = bundled
    priceSource = "bundled " + BundledPriceSnapshot.date
    return bundled
  }

  private func makeReport(settings: AIUsageSettings, now: Date, calendar: Calendar) -> UsageReport {
    let cache = loadedCache()
    let aggregator = UsageAggregator(
      calendar: calendar, retentionDays: settings.retentionDays,
      resolver: ModelPriceResolver(table: loadedTable(), aliases: settings.aliases))
    return UsageReport(
      aggregation: aggregator.aggregate(cache.allRecords, now: now), generatedAt: now,
      skippedRecords: cache.skippedRecords, priceSource: priceSource,
      pricesRefreshedAt: priceRefreshedAt)
  }

  /// The downloaded table on top of the bundled snapshot, so a download cannot take a bundled
  /// price away. Where both have a model, the newer of the two wins: an app update may ship a
  /// snapshot that is newer than a download made months ago.
  private static func layered(refreshed: [String: ModelPrice], fetched: Date) -> ModelPriceTable {
    let bundled = ModelPriceTable.bundled().models
    let bundledIsNewer = BundledPriceSnapshot.date > day(fetched)
    return ModelPriceTable(
      models: bundledIsNewer
        ? refreshed.merging(bundled) { _, new in new }
        : bundled.merging(refreshed) { _, new in new })
  }

  private static func day(_ date: Date) -> String {
    UsageDay(date, calendar: Calendar(identifier: .gregorian)).description
  }
}
