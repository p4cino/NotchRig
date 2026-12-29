import Foundation
import Testing

@testable import PluginAIQuota

#if os(macOS)
  import SQLite3
#endif

private struct StubSDKSource: CursorSDKUsageSource {
  var result: Result<[CursorSDKRunRecord], QuotaError>

  func runs(in directory: String, since: Date) async throws -> [CursorSDKRunRecord] {
    try result.get()
  }
}

private struct StubSnapshotSource: CursorUsageSnapshotSource {
  var result: Result<Data, QuotaError>

  func snapshotJSON(at path: String) async throws -> Data {
    try result.get()
  }
}

private func snapshotJSON(
  periodStart: Date = Date(timeIntervalSince1970: 1_796_083_200),  // 2026-12-01 UTC
  periodEnd: Date = Date(timeIntervalSince1970: 1_798_761_600),  // 2027-01-01 UTC
  fetchedAt: Date,
  spendCents: Int = 54_949,
  effectiveLimitCents: Int = 80_000,
  totalTokens: String = "7118813564"
) -> Data {
  let response =
    #"{"dailySpend":[{"day":"1796083200000","category":"deepseek","spendCents":\#(spendCents),"totalTokens":"\#(totalTokens)"}],"effectiveLimitCents":\#(effectiveLimitCents)}"#
  let escapedResponse =
    response
    .replacingOccurrences(of: "\\", with: "\\\\")
    .replacingOccurrences(of: "\"", with: "\\\"")
  let json = """
    {"version":2,"authId":"auth0|SHOULD_NOT_APPEAR","teamId":123,"userId":456,
     "periodStartMs":\(Int64(periodStart.timeIntervalSince1970 * 1000)),
     "periodEndMs":\(Int64(periodEnd.timeIntervalSince1970 * 1000)),
     "fetchedAt":\(Int64(fetchedAt.timeIntervalSince1970 * 1000)),
     "charts":[{"periodStartMs":\(Int64(periodStart.timeIntervalSince1970 * 1000)),
                "periodEndMs":\(Int64(periodEnd.timeIntervalSince1970 * 1000)),
                "fetchedAt":\(Int64(fetchedAt.timeIntervalSince1970 * 1000)),
                "response":"\(escapedResponse)"}]}
    """
  return Data(json.utf8)
}

private func sdkRecord(
  id: String, createdAt: Date = quotaNow.addingTimeInterval(-3600), finishedAt: Date? = nil,
  totalTokens: Int = 4_000_000, inputTokens: Int = 3_900_000, outputTokens: Int = 100_000
) -> CursorSDKRunRecord {
  CursorSDKRunRecord(
    runID: id,
    model: "deepseek-v41-flash-1017",
    createdAt: createdAt,
    finishedAt: finishedAt,
    usageJSON:
      #"{"inputTokens":\#(inputTokens),"outputTokens":\#(outputTokens),"cacheReadTokens":0,"cacheWriteTokens":0,"reasoningTokens":0,"totalTokens":\#(totalTokens)}"#
  )
}

private func cursorSettings(
  projectsDirectory: String = "/tmp/cursor-projects",
  monthlyTokenBudget: Double = 10_000_000,
  useSnapshot: Bool = true,
  stateDatabasePath: String = "/tmp/state.vscdb",
  snapshotMaxAgeHours: Int = 24
) -> CursorSettings {
  var settings = CursorSettings()
  settings.isEnabled = true
  settings.projectsDirectory = projectsDirectory
  settings.monthlyTokenBudget = monthlyTokenBudget
  settings.useEnterpriseSnapshotFallback = useSnapshot
  settings.stateDatabasePath = stateDatabasePath
  settings.snapshotMaxAgeHours = snapshotMaxAgeHours
  return settings
}

struct CursorSnapshotParserTests {
  @Test func parsesCurrentPeriodChartAndDiscardsIdentityFields() throws {
    let fetchedAt = quotaNow.addingTimeInterval(-600)
    let summary = try #require(
      CursorSnapshotParser.parse(snapshotJSON(fetchedAt: fetchedAt), containing: quotaNow))
    #expect(summary.spendCents == 54_949)
    #expect(summary.effectiveLimitCents == 80_000)
    #expect(summary.totalTokens == 7_118_813_564)
    #expect(summary.fetchedAt == fetchedAt)
    #expect(!"\(summary)".contains("SHOULD_NOT_APPEAR"))
  }

  @Test func picksNewestChartMatchingCurrentPeriod() throws {
    let startMs = Int64(1_796_083_200_000)
    let endMs = Int64(1_798_761_600_000)
    let olderMs = Int64((quotaNow.timeIntervalSince1970 - 7200) * 1000)
    let newerMs = Int64((quotaNow.timeIntervalSince1970 - 600) * 1000)
    let json = """
      {"version":2,"charts":[
        {"periodStartMs":1793491200000,"periodEndMs":1796083200000,"fetchedAt":\(newerMs),
         "response":{"dailySpend":[{"spendCents":99999,"totalTokens":"50"}],"effectiveLimitCents":80000}},
        {"periodStartMs":\(startMs),"periodEndMs":\(endMs),"fetchedAt":\(olderMs),
         "response":{"dailySpend":[{"spendCents":1000,"totalTokens":"100"}],"effectiveLimitCents":80000}},
        {"periodStartMs":\(startMs),"periodEndMs":\(endMs),"fetchedAt":\(newerMs),
         "response":{"dailySpend":[{"spendCents":2500,"totalTokens":250}],"effectiveLimitCents":80000}}
      ]}
      """
    let summary = try #require(CursorSnapshotParser.parse(Data(json.utf8), containing: quotaNow))
    #expect(summary.spendCents == 2500)
    #expect(summary.totalTokens == 250)
  }

  @Test func rejectsZeroLimitOversizedPayloadAndWrongPeriod() {
    let zeroLimit = snapshotJSON(fetchedAt: quotaNow, effectiveLimitCents: 0)
    #expect(CursorSnapshotParser.parse(zeroLimit, containing: quotaNow) == nil)

    let wrongPeriod = snapshotJSON(
      periodStart: Date(timeIntervalSince1970: 1_793_491_200),
      periodEnd: Date(timeIntervalSince1970: 1_796_083_200),
      fetchedAt: quotaNow)
    #expect(CursorSnapshotParser.parse(wrongPeriod, containing: quotaNow) == nil)

    let oversized = Data(repeating: 0x20, count: CursorLimits.maximumSnapshotBytes + 1)
    #expect(CursorSnapshotParser.parse(oversized, containing: quotaNow) == nil)
  }

  @Test func clampsNegativeValuesInDailySpend() throws {
    let json = """
      {"version":2,"charts":[
        {"periodStartMs":1796083200000,"periodEndMs":1798761600000,
         "fetchedAt":\(Int64(quotaNow.timeIntervalSince1970 * 1000)),
         "response":{"dailySpend":[{"spendCents":500,"totalTokens":"1000"},{"spendCents":-200,"totalTokens":"-50"}],"effectiveLimitCents":1000}}
      ]}
      """
    let summary = try #require(CursorSnapshotParser.parse(Data(json.utf8), containing: quotaNow))
    #expect(summary.spendCents == 500)
    #expect(summary.totalTokens == 1000)
  }
}

struct CursorSDKUsageParserTests {
  @Test func filtersToCurrentUTCMonthDeduplicatesAndFallsBackWhenTotalMissing() throws {
    let month = BillingMonth(containing: quotaNow)
    let previousMonth = month.start.addingTimeInterval(-1)
    let firstAt = quotaNow.addingTimeInterval(-3600)
    let laterAt = quotaNow.addingTimeInterval(-1800)
    let records = [
      sdkRecord(id: "old", createdAt: previousMonth, totalTokens: 9_999_999),
      sdkRecord(id: "dup", createdAt: firstAt, finishedAt: firstAt, totalTokens: 1_000),
      sdkRecord(id: "dup", createdAt: firstAt, finishedAt: laterAt, totalTokens: 2_500),
      CursorSDKRunRecord(
        runID: "no-total", model: "m", createdAt: firstAt, finishedAt: firstAt,
        usageJSON: #"{"inputTokens":400,"outputTokens":-10}"#),
      CursorSDKRunRecord(
        runID: "corrupt", model: "m", createdAt: firstAt, finishedAt: firstAt,
        usageJSON: "{not json"),
    ]
    let totals = try #require(CursorSDKUsageParser.summarize(records, in: month))
    #expect(totals.runCount == 2)
    #expect(totals.totalTokens == 2_900)
    #expect(totals.latestAt == laterAt)
  }
}

struct CursorUsageProviderFallbackTests {
  @Test func freshSnapshotWinsOverLocalSDKTokens() async throws {
    let fresh = quotaNow.addingTimeInterval(-3600)
    let provider = CursorUsageProvider(
      sdkSource: StubSDKSource(result: .success([sdkRecord(id: "r1", totalTokens: 5_000_000)])),
      snapshotSource: StubSnapshotSource(result: .success(snapshotJSON(fetchedAt: fresh))),
      settings: cursorSettings())
    let reading = try await provider.fetch(now: quotaNow)
    let window = try #require(reading.windows.first)
    #expect(window.id == CursorUsageProvider.spendWindowID)
    #expect(window.percent == 69)
    #expect(window.detail?.contains("cached snapshot") == true)
    #expect(reading.observedAt == fresh)
  }

  @Test func emptyStateDatabasePathUsesAutoDetection() async throws {
    let fresh = quotaNow.addingTimeInterval(-300)
    let provider = CursorUsageProvider(
      sdkSource: nil,
      snapshotSource: StubSnapshotSource(result: .success(snapshotJSON(fetchedAt: fresh))),
      settings: cursorSettings(projectsDirectory: "", useSnapshot: true, stateDatabasePath: ""))
    let reading = try await provider.fetch(now: quotaNow)
    #expect(reading.windows.first?.id == CursorUsageProvider.spendWindowID)
    #expect(reading.observedAt == fresh)
  }

  @Test func buildsDefaultStateDatabaseCandidatesAndDisplayPaths() {
    let candidates = CursorPaths.stateDatabaseCandidates(homeDirectory: "/Users/alice/")
    #expect(
      candidates == [
        "/Users/alice/Library/Application Support/Cursor/User/globalStorage/state.vscdb",
        "/Users/alice/Library/Application Support/Grok Build/User/globalStorage/state.vscdb",
        "/Users/alice/Library/Application Support/GrokBuild/User/globalStorage/state.vscdb",
      ])
    #expect(
      CursorPaths.displayPath(candidates[0], homeDirectory: "/Users/alice")
        == "~/Library/Application Support/Cursor/User/globalStorage/state.vscdb")
    #expect(
      CursorPaths.displayPath("/tmp/custom.vscdb", homeDirectory: "/Users/alice")
        == "/tmp/custom.vscdb")
  }

  @Test func staleSnapshotFallsBackToFreshLocalSDKTokens() async throws {
    let stale = quotaNow.addingTimeInterval(-48 * 3600)
    let runAt = quotaNow.addingTimeInterval(-120)
    let provider = CursorUsageProvider(
      sdkSource: StubSDKSource(
        result: .success([sdkRecord(id: "r1", finishedAt: runAt, totalTokens: 6_000_000)])),
      snapshotSource: StubSnapshotSource(result: .success(snapshotJSON(fetchedAt: stale))),
      settings: cursorSettings(monthlyTokenBudget: 10_000_000))
    let reading = try await provider.fetch(now: quotaNow)
    let window = try #require(reading.windows.first)
    #expect(window.id == CursorUsageProvider.tokensWindowID)
    #expect(window.percent == 60)
    #expect(window.detail?.contains("SDK/T3") == true)
    #expect(reading.observedAt == runAt)
  }

  @Test func snapshotDisabledOrFailingUsesLocalSDKTokens() async throws {
    let provider = CursorUsageProvider(
      sdkSource: StubSDKSource(result: .success([sdkRecord(id: "r1", totalTokens: 2_500_000)])),
      snapshotSource: StubSnapshotSource(result: .failure(.noData("missing"))),
      settings: cursorSettings(monthlyTokenBudget: 10_000_000, useSnapshot: true))
    let reading = try await provider.fetch(now: quotaNow)
    #expect(reading.windows.first?.id == CursorUsageProvider.tokensWindowID)
    #expect(reading.windows.first?.percent == 25)

    let snapshotOff = CursorUsageProvider(
      sdkSource: StubSDKSource(result: .success([sdkRecord(id: "r1", totalTokens: 3_000_000)])),
      snapshotSource: StubSnapshotSource(result: .success(snapshotJSON(fetchedAt: quotaNow))),
      settings: cursorSettings(monthlyTokenBudget: 10_000_000, useSnapshot: false))
    let offReading = try await snapshotOff.fetch(now: quotaNow)
    #expect(offReading.windows.first?.id == CursorUsageProvider.tokensWindowID)
    #expect(offReading.windows.first?.percent == 30)
  }

  @Test func staleSnapshotIsUsedAsLastResortWhenLocalHasNoDataOrNoBudget() async throws {
    let stale = quotaNow.addingTimeInterval(-72 * 3600)
    let emptyLocal = CursorUsageProvider(
      sdkSource: StubSDKSource(result: .failure(.noData("empty"))),
      snapshotSource: StubSnapshotSource(result: .success(snapshotJSON(fetchedAt: stale))),
      settings: cursorSettings(monthlyTokenBudget: 10_000_000))
    let reading = try await emptyLocal.fetch(now: quotaNow)
    let window = try #require(reading.windows.first)
    #expect(window.id == CursorUsageProvider.spendWindowID)
    #expect(window.detail?.contains("stale snapshot") == true)
    #expect(reading.observedAt == stale)

    let noBudget = CursorUsageProvider(
      sdkSource: StubSDKSource(result: .success([sdkRecord(id: "r1", totalTokens: 5_000_000)])),
      snapshotSource: StubSnapshotSource(result: .success(snapshotJSON(fetchedAt: stale))),
      settings: cursorSettings(monthlyTokenBudget: 0))
    let noBudgetReading = try await noBudget.fetch(now: quotaNow)
    #expect(noBudgetReading.windows.first?.id == CursorUsageProvider.spendWindowID)
    #expect(noBudgetReading.windows.first?.detail?.contains("stale snapshot") == true)
  }

  @Test func localRunsWithoutBudgetAndNoSnapshotReturnEmptyWindows() async throws {
    let runAt = quotaNow.addingTimeInterval(-300)
    let provider = CursorUsageProvider(
      sdkSource: StubSDKSource(
        result: .success([sdkRecord(id: "r1", finishedAt: runAt, totalTokens: 5_000_000)])),
      snapshotSource: nil,
      settings: cursorSettings(monthlyTokenBudget: 0, useSnapshot: false))
    let reading = try await provider.fetch(now: quotaNow)
    #expect(reading.windows.isEmpty)
    #expect(reading.observedAt == runAt)
  }

  @Test func throwsNoDataWhenBothSourcesHaveNothing() async throws {
    let provider = CursorUsageProvider(
      sdkSource: StubSDKSource(result: .success([])),
      snapshotSource: StubSnapshotSource(result: .failure(.noData("none"))),
      settings: cursorSettings())
    await #expect(throws: QuotaError.self) {
      try await provider.fetch(now: quotaNow)
    }
  }

  @Test func accessDeniedPropagatesWhenNoOtherSourceProducesData() async throws {
    let provider = CursorUsageProvider(
      sdkSource: StubSDKSource(result: .failure(.accessDenied)),
      snapshotSource: nil,
      settings: cursorSettings(useSnapshot: false))
    await #expect(throws: QuotaError.accessDenied) {
      try await provider.fetch(now: quotaNow)
    }
  }
}

#if os(macOS)
  struct SQLiteCursorUsageSourcesTests {
    private func execute(_ db: OpaquePointer, _ sql: String) throws {
      var errorMessage: UnsafeMutablePointer<CChar>?
      let code = sqlite3_exec(db, sql, nil, nil, &errorMessage)
      defer { sqlite3_free(errorMessage) }
      guard code == SQLITE_OK else {
        let message = errorMessage.map { String(cString: $0) } ?? "sqlite error \(code)"
        Issue.record("SQLite exec failed: \(message)")
        throw QuotaError.unreadableResponse
      }
    }

    private func makeTempDir() throws -> URL {
      let url = FileManager.default.temporaryDirectory
        .appending(path: "cursor-quota-test-\(UUID().uuidString)", directoryHint: .isDirectory)
      try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
      return url
    }

    @Test func readsUncheckpointedWALRowsAndIgnoresCorruptDatabaseAndSymlinks() async throws {
      let root = try makeTempDir()
      defer { try? FileManager.default.removeItem(at: root) }

      let storeDir = root.appending(
        path: "proj-a/sdk-agent-store/hash1", directoryHint: .isDirectory)
      try FileManager.default.createDirectory(at: storeDir, withIntermediateDirectories: true)
      let dbURL = storeDir.appending(path: "index.db", directoryHint: .notDirectory)

      var writer: OpaquePointer?
      #expect(sqlite3_open(dbURL.path(percentEncoded: false), &writer) == SQLITE_OK)
      let writerDB = try #require(writer)
      defer { sqlite3_close(writerDB) }

      try execute(writerDB, "PRAGMA journal_mode=WAL;")
      try execute(
        writerDB,
        """
        CREATE TABLE runs (
          run_id TEXT PRIMARY KEY,
          model TEXT,
          created_at TEXT NOT NULL,
          finished_at TEXT,
          usage_json TEXT
        );
        """)
      try execute(
        writerDB,
        """
        INSERT INTO runs (run_id, model, created_at, finished_at, usage_json) VALUES (
          'wal-run-1',
          'deepseek-v41-flash-1017',
          '2026-12-15T10:00:00.000Z',
          '2026-12-15T10:01:00.000Z',
          '{"inputTokens":1000,"outputTokens":250,"cacheReadTokens":0,"cacheWriteTokens":0,"reasoningTokens":0,"totalTokens":1250}'
        );
        """)

      // Corrupt database next to the valid store must not abort the scan.
      let corruptDir = root.appending(
        path: "proj-b/sdk-agent-store/hash2", directoryHint: .isDirectory)
      try FileManager.default.createDirectory(at: corruptDir, withIntermediateDirectories: true)
      try Data("not sqlite".utf8).write(to: corruptDir.appending(path: "index.db"))

      // Symlinked store directory must be skipped.
      let linkParent = root.appending(path: "proj-c/sdk-agent-store", directoryHint: .isDirectory)
      try FileManager.default.createDirectory(at: linkParent, withIntermediateDirectories: true)
      try FileManager.default.createSymbolicLink(
        at: linkParent.appending(path: "linked"),
        withDestinationURL: storeDir)

      // Keep writer open so rows stay in `-wal` without checkpointing on close.
      let source = SQLiteCursorSDKUsageSource()
      let records = try await source.runs(
        in: root.path(percentEncoded: false),
        since: Date(timeIntervalSince1970: 1_796_083_200))
      #expect(records.count == 1)
      #expect(records.first?.runID == "wal-run-1")
    }

    @Test func readsOnlySnapshotKeyFromStateDatabaseWithSpacesAndHashInPath() async throws {
      let root = try makeTempDir()
      defer { try? FileManager.default.removeItem(at: root) }

      let nested = root.appending(
        path: "Application Support/Cursor #1", directoryHint: .isDirectory)
      try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
      let dbURL = nested.appending(path: "state.vscdb", directoryHint: .notDirectory)

      var db: OpaquePointer?
      #expect(sqlite3_open(dbURL.path(percentEncoded: false), &db) == SQLITE_OK)
      let handle = try #require(db)
      defer { sqlite3_close(handle) }

      try execute(handle, "CREATE TABLE ItemTable (key TEXT UNIQUE, value BLOB);")
      let payload = snapshotJSON(fetchedAt: quotaNow)
      let sql = "INSERT INTO ItemTable (key, value) VALUES (?, ?);"
      var statement: OpaquePointer?
      #expect(sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK)
      let stmt = try #require(statement)
      defer { sqlite3_finalize(stmt) }

      CursorLimits.snapshotKey.withCString { keyPtr in
        _ = sqlite3_bind_text(stmt, 1, keyPtr, -1, nil)
        payload.withUnsafeBytes { rawBuffer in
          _ = sqlite3_bind_blob(stmt, 2, rawBuffer.baseAddress, Int32(rawBuffer.count), nil)
          #expect(sqlite3_step(stmt) == SQLITE_DONE)
        }
      }
      try execute(
        handle, "INSERT INTO ItemTable (key, value) VALUES ('cursorAuth/dummy', 'SECRET');")

      let source = SQLiteCursorUsageSnapshotSource()
      let data = try await source.snapshotJSON(at: dbURL.path(percentEncoded: false))
      let summary = try #require(CursorSnapshotParser.parse(data, containing: quotaNow))
      #expect(summary.spendCents == 54_949)
    }

    @Test func rejectsOversizedSnapshotBlob() async throws {
      let root = try makeTempDir()
      defer { try? FileManager.default.removeItem(at: root) }

      let dbURL = root.appending(path: "state.vscdb", directoryHint: .notDirectory)
      var db: OpaquePointer?
      #expect(sqlite3_open(dbURL.path(percentEncoded: false), &db) == SQLITE_OK)
      let handle = try #require(db)
      defer { sqlite3_close(handle) }

      try execute(handle, "CREATE TABLE ItemTable (key TEXT UNIQUE, value BLOB);")
      let oversized = Data(repeating: 0x41, count: CursorLimits.maximumSnapshotBytes + 1)
      let sql = "INSERT INTO ItemTable (key, value) VALUES (?, ?);"
      var statement: OpaquePointer?
      #expect(sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK)
      let stmt = try #require(statement)
      defer { sqlite3_finalize(stmt) }

      CursorLimits.snapshotKey.withCString { keyPtr in
        _ = sqlite3_bind_text(stmt, 1, keyPtr, -1, nil)
        oversized.withUnsafeBytes { rawBuffer in
          _ = sqlite3_bind_blob(stmt, 2, rawBuffer.baseAddress, Int32(rawBuffer.count), nil)
          #expect(sqlite3_step(stmt) == SQLITE_DONE)
        }
      }

      let source = SQLiteCursorUsageSnapshotSource()
      await #expect(throws: QuotaError.responseTooLarge) {
        try await source.snapshotJSON(at: dbURL.path(percentEncoded: false))
      }
    }

    @Test func autoDetectsStateDatabaseSkippingSymlinksAndFallsBackToGrokBuild() async throws {
      let fakeHome = try makeTempDir()
      defer { try? FileManager.default.removeItem(at: fakeHome) }

      let emptySource = SQLiteCursorUsageSnapshotSource(homeDirectory: fakeHome)
      await #expect(throws: QuotaError.self) {
        try await emptySource.snapshotJSON(at: "")
      }

      let cursorDir = fakeHome.appending(
        path: "Library/Application Support/Cursor/User/globalStorage", directoryHint: .isDirectory)
      let grokDir = fakeHome.appending(
        path: "Library/Application Support/Grok Build/User/globalStorage",
        directoryHint: .isDirectory)
      try FileManager.default.createDirectory(at: cursorDir, withIntermediateDirectories: true)
      try FileManager.default.createDirectory(at: grokDir, withIntermediateDirectories: true)

      let realGrokDB = grokDir.appending(path: "state.vscdb", directoryHint: .notDirectory)
      var db: OpaquePointer?
      #expect(sqlite3_open(realGrokDB.path(percentEncoded: false), &db) == SQLITE_OK)
      let handle = try #require(db)
      defer { sqlite3_close(handle) }
      try execute(handle, "CREATE TABLE ItemTable (key TEXT UNIQUE, value BLOB);")
      let payload = snapshotJSON(fetchedAt: quotaNow)
      let sql = "INSERT INTO ItemTable (key, value) VALUES (?, ?);"
      var statement: OpaquePointer?
      #expect(sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK)
      let stmt = try #require(statement)
      defer { sqlite3_finalize(stmt) }
      CursorLimits.snapshotKey.withCString { keyPtr in
        _ = sqlite3_bind_text(stmt, 1, keyPtr, -1, nil)
        payload.withUnsafeBytes { rawBuffer in
          _ = sqlite3_bind_blob(stmt, 2, rawBuffer.baseAddress, Int32(rawBuffer.count), nil)
          #expect(sqlite3_step(stmt) == SQLITE_DONE)
        }
      }

      // Symlink in Cursor's slot must be skipped in favor of Grok Build's real file.
      try FileManager.default.createSymbolicLink(
        at: cursorDir.appending(path: "state.vscdb"), withDestinationURL: realGrokDB)

      let detected = SQLiteCursorUsageSnapshotSource.detectStateDatabase(homeDirectory: fakeHome)
      #expect(detected == realGrokDB.path(percentEncoded: false))

      let data = try await emptySource.snapshotJSON(at: "")
      let summary = try #require(CursorSnapshotParser.parse(data, containing: quotaNow))
      #expect(summary.spendCents == 54_949)
    }
  }
#endif
