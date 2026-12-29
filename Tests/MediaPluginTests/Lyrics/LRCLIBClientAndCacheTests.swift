import Foundation
import NotchSHA256
import NotchTestSupport
import Synchronization
import Testing

@testable import PluginLyrics

private final class FakeClock: Sendable {
  private let current: Mutex<Date>

  init(_ start: Date = Date(timeIntervalSince1970: 1_700_000_000)) {
    self.current = Mutex(start)
  }

  var now: Date {
    current.withLock { $0 }
  }

  func advance(by seconds: TimeInterval) {
    current.withLock { $0 = $0.addingTimeInterval(seconds) }
  }
}

private actor MockTransport: LyricsHTTPTransport {
  struct RecordedRequest: Equatable, Sendable {
    let url: URL
    let headers: [String: String]
  }

  private let handler: @Sendable (URL, [String: String]) throws -> LyricsHTTPResponse
  private(set) var requests: [RecordedRequest] = []

  init(handler: @escaping @Sendable (URL, [String: String]) throws -> LyricsHTTPResponse) {
    self.handler = handler
  }

  func get(_ url: URL, headers: [String: String]) async throws -> LyricsHTTPResponse {
    requests.append(RecordedRequest(url: url, headers: headers))
    return try handler(url, headers)
  }
}

struct LRCLIBClientAndCacheTests {
  // MARK: - NotchSHA256

  @Test func sha256MatchesNISTVectors() {
    #expect(
      NotchSHA256.hexDigest("")
        == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
    )
    #expect(
      NotchSHA256.hexDigest("abc")
        == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
    )
    #expect(
      NotchSHA256.hexDigest(
        "abcdefghbcdefghicdefghijdefghijkefghijklfghijklmghijklmnhijklmno"
          + "ijklmnopjklmnopqklmnopqrlmnopqrsmnopqrstnopqrstu"
      ) == "cf5b16a778af8380036ce59e7b0492370b249b11e8f07a51afac45037afee9d1"
    )
    #expect(
      NotchSHA256.hexDigest(Data(repeating: 0x61, count: 64))
        == "ffe054fe7ae0cb6dc65c3af9b61d5209f439851db43d0ba5997337df154668eb"
    )
  }

  // MARK: - LRCLIBSecurityPolicy

  @Test func requestSecurityPolicyAcceptsOnlyAllowedHTTPSURLs() throws {
    let valid = try #require(URL(string: "https://lrclib.net/api/get?track_name=Hello"))
    let validUpper = try #require(URL(string: "HTTPS://LRCLIB.NET:443/api/search"))
    #expect(LRCLIBSecurityPolicy.isAllowedRequestURL(valid))
    #expect(LRCLIBSecurityPolicy.isAllowedRequestURL(validUpper))

    let rejected = [
      "http://lrclib.net/api/get",
      "https://www.lrclib.net/api/get",
      "https://example.com/api/get",
      "https://lrclib.net.evil.com/api/get",
      "https://notlrclib.net/api/get",
      "https://user@lrclib.net/api/get",
      "https://user:pass@lrclib.net/api/get",
      "https://@lrclib.net/api/get",
      "https://lrclib.net:8443/api/get",
    ]
    for raw in rejected {
      let url = try #require(URL(string: raw))
      #expect(!LRCLIBSecurityPolicy.isAllowedRequestURL(url), "Expected rejection for \(raw)")
    }
  }

  @Test func redirectSecurityPolicyAllowsSubdomainsAndBlocksDowngradesOrForeignHosts() throws {
    #expect(
      LRCLIBSecurityPolicy.shouldAllowRedirect(
        to: URL(string: "https://www.lrclib.net/api/get")
      )
    )
    #expect(
      LRCLIBSecurityPolicy.shouldAllowRedirect(
        to: URL(string: "https://lrclib.net:443/api/get")
      )
    )
    #expect(!LRCLIBSecurityPolicy.shouldAllowRedirect(to: nil))

    let blocked = [
      "http://lrclib.net/api/get",
      "http://www.lrclib.net/api/get",
      "https://evil.com/api/get",
      "https://lrclib.net.evil.com/api/get",
      "https://notlrclib.net/api/get",
      "https://user@www.lrclib.net/api/get",
      "https://www.lrclib.net:8443/api/get",
    ]
    for raw in blocked {
      let url = try #require(URL(string: raw))
      #expect(!LRCLIBSecurityPolicy.shouldAllowRedirect(to: url), "Expected block for \(raw)")
    }
  }

  // MARK: - LRCLIBClient

  @Test func fetchLyricsExactHitSyncedPlainAndInstrumental() async throws {
    let query = try #require(
      LyricsTrackQuery(title: "Track", artist: "Artist", album: "Album", duration: 180)
    )

    let syncedJSON = """
      {
        "id": 1,
        "trackName": "Track",
        "artistName": "Artist",
        "albumName": "Album",
        "duration": 180.0,
        "instrumental": false,
        "plainLyrics": "Plain fallback",
        "syncedLyrics": "[00:05.00] First line\\n[00:10.00] Second line"
      }
      """
    let syncedTransport = MockTransport { _, _ in
      LyricsHTTPResponse(statusCode: 200, data: Data(syncedJSON.utf8))
    }
    let syncedResult = try await LRCLIBClient(transport: syncedTransport).fetchLyrics(for: query)
    guard case .synced(let synced) = syncedResult else {
      Issue.record("Expected synced lyrics, got \(syncedResult)")
      return
    }
    #expect(synced.lines.map(\.text) == ["First line", "Second line"])

    let requests = await syncedTransport.requests
    #expect(requests.count == 1)
    let recorded = try #require(requests.first)
    #expect(recorded.headers["Accept"] == "application/json")
    #expect(recorded.headers["User-Agent"] == LRCLIBClient.userAgent)
    let components = try #require(URLComponents(url: recorded.url, resolvingAgainstBaseURL: false))
    #expect(components.path == "/api/get")
    #expect(
      Set(components.queryItems ?? [])
        == Set([
          URLQueryItem(name: "track_name", value: "Track"),
          URLQueryItem(name: "artist_name", value: "Artist"),
          URLQueryItem(name: "album_name", value: "Album"),
          URLQueryItem(name: "duration", value: "180"),
        ])
    )

    let plainJSON = """
      {
        "id": 2,
        "plainLyrics": "Line one\\nLine two"
      }
      """
    let plainTransport = MockTransport { _, _ in
      LyricsHTTPResponse(statusCode: 200, data: Data(plainJSON.utf8))
    }
    let plainResult = try await LRCLIBClient(transport: plainTransport).fetchLyrics(for: query)
    #expect(plainResult == .plain(["Line one", "Line two"]))

    let instrumentalJSON = """
      {
        "id": 3,
        "instrumental": true
      }
      """
    let instrumentalTransport = MockTransport { _, _ in
      LyricsHTTPResponse(statusCode: 200, data: Data(instrumentalJSON.utf8))
    }
    let instrumentalResult = try await LRCLIBClient(transport: instrumentalTransport)
      .fetchLyrics(for: query)
    #expect(instrumentalResult == .instrumental)
  }

  @Test func fetchLyricsTruncatesQueryFieldsWithoutEllipsis() async throws {
    let longTitle = String(repeating: "t", count: 350)
    let longArtist = String(repeating: "a", count: 350)
    let longAlbum = String(repeating: "b", count: 350)
    let query = try #require(
      LyricsTrackQuery(title: longTitle, artist: longArtist, album: longAlbum)
    )

    let transport = MockTransport { _, _ in
      LyricsHTTPResponse(
        statusCode: 200,
        data: Data(#"{"instrumental": true}"#.utf8)
      )
    }
    _ = try await LRCLIBClient(transport: transport).fetchLyrics(for: query)
    let url = try #require(await transport.requests.first?.url)
    let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
    for item in items {
      let value = try #require(item.value)
      #expect(value.count == LRCLIBSecurityPolicy.maximumQueryFieldLength)
      #expect(!value.contains("…"))
    }
  }

  @Test func fetchLyricsFallsBackToSearchOn404OrEmptyRecord() async throws {
    let query = try #require(
      LyricsTrackQuery(title: "Midnight", artist: "Echo", album: "LP", duration: 200)
    )

    let searchPayload = """
      [
        {
          "trackName": "Midnight",
          "artistName": "Echo",
          "duration": 201.0,
          "plainLyrics": "From search"
        }
      ]
      """

    let notFoundThenSearch = MockTransport { url, _ in
      if url.path == "/api/get" {
        return LyricsHTTPResponse(statusCode: 404, data: Data())
      }
      return LyricsHTTPResponse(statusCode: 200, data: Data(searchPayload.utf8))
    }
    let resultFrom404 = try await LRCLIBClient(transport: notFoundThenSearch)
      .fetchLyrics(for: query)
    #expect(resultFrom404 == .plain(["From search"]))
    let pathsAfter404 = await notFoundThenSearch.requests.map(\.url.path)
    #expect(pathsAfter404 == ["/api/get", "/api/search"])

    let searchURL = try #require(await notFoundThenSearch.requests.last?.url)
    let searchItems = try #require(
      URLComponents(url: searchURL, resolvingAgainstBaseURL: false)?.queryItems
    )
    #expect(
      searchItems == [
        URLQueryItem(name: "track_name", value: "Midnight"),
        URLQueryItem(name: "artist_name", value: "Echo"),
      ]
    )

    let emptyGetThenSearch = MockTransport { url, _ in
      if url.path == "/api/get" {
        return LyricsHTTPResponse(statusCode: 200, data: Data(#"{"id": 10}"#.utf8))
      }
      return LyricsHTTPResponse(statusCode: 200, data: Data(searchPayload.utf8))
    }
    let resultFromEmpty = try await LRCLIBClient(transport: emptyGetThenSearch)
      .fetchLyrics(for: query)
    #expect(resultFromEmpty == .plain(["From search"]))
    let pathsAfterEmpty = await emptyGetThenSearch.requests.map(\.url.path)
    #expect(pathsAfterEmpty == ["/api/get", "/api/search"])
  }

  @Test func fetchLyricsSkipsGetWhenArtistIsMissing() async throws {
    let query = try #require(LyricsTrackQuery(title: "Solo Track", artist: "", album: "Single"))
    let transport = MockTransport { _, _ in
      LyricsHTTPResponse(
        statusCode: 200,
        data: Data(#"[{"trackName": "Solo Track", "plainLyrics": "Only line"}]"#.utf8)
      )
    }

    let result = try await LRCLIBClient(transport: transport).fetchLyrics(for: query)
    #expect(result == .plain(["Only line"]))
    let requests = await transport.requests
    #expect(requests.count == 1)
    #expect(requests[0].url.path == "/api/search")
    let items = try #require(
      URLComponents(url: requests[0].url, resolvingAgainstBaseURL: false)?.queryItems
    )
    #expect(items == [URLQueryItem(name: "track_name", value: "Solo Track")])
  }

  @Test func selectBestMatchPrefersSyncedCloseDurationAndRejectsWildMismatch() throws {
    let query = try #require(
      LyricsTrackQuery(title: "Aurora", artist: "Nord", album: "Skies", duration: 200)
    )

    let plainClose = LRCLIBRecord(
      id: 1,
      trackName: "Aurora",
      artistName: "Nord",
      albumName: "Skies",
      duration: 200,
      instrumental: false,
      plainLyrics: "Plain close",
      syncedLyrics: nil
    )
    let syncedClose = LRCLIBRecord(
      id: 2,
      trackName: "aurora",
      artistName: "nord",
      albumName: "Other",
      duration: 201.5,
      instrumental: false,
      plainLyrics: nil,
      syncedLyrics: "[00:01.00] Synced close"
    )
    let best = LRCLIBClient.selectBestMatch(from: [plainClose, syncedClose], for: query)
    guard case .synced(let synced) = best else {
      Issue.record("Expected synced candidate to win, got \(best)")
      return
    }
    #expect(synced.lines.map(\.text) == ["Synced close"])

    let wildlyMismatched = LRCLIBRecord(
      id: 3,
      trackName: "Different Song",
      artistName: "Someone Else",
      albumName: nil,
      duration: 320,
      instrumental: false,
      plainLyrics: "Wrong track",
      syncedLyrics: nil
    )
    #expect(LRCLIBClient.selectBestMatch(from: [wildlyMismatched], for: query) == .notFound)

    let tiedFirst = LRCLIBRecord(
      id: 4,
      trackName: "Aurora",
      artistName: "Nord",
      albumName: nil,
      duration: 200,
      instrumental: false,
      plainLyrics: "First tie",
      syncedLyrics: nil
    )
    let tiedSecond = LRCLIBRecord(
      id: 5,
      trackName: "Aurora",
      artistName: "Nord",
      albumName: nil,
      duration: 200,
      instrumental: false,
      plainLyrics: "Second tie",
      syncedLyrics: nil
    )
    #expect(
      LRCLIBClient.selectBestMatch(from: [tiedFirst, tiedSecond], for: query)
        == .plain(["First tie"])
    )
  }

  @Test func fetchLyricsCapsSearchCandidatesAtMaximum() async throws {
    let query = try #require(LyricsTrackQuery(title: "Cap", artist: "Band", duration: 200))
    let filler = LRCLIBRecord(
      id: 1,
      trackName: "Cap",
      artistName: "Band",
      albumName: nil,
      duration: 200,
      instrumental: false,
      plainLyrics: "Plain candidate",
      syncedLyrics: nil
    )
    let syncedLate = LRCLIBRecord(
      id: 51,
      trackName: "Cap",
      artistName: "Band",
      albumName: nil,
      duration: 200,
      instrumental: false,
      plainLyrics: nil,
      syncedLyrics: "[00:02.00] Beyond cap"
    )
    let records =
      Array(repeating: filler, count: LRCLIBClient.maximumSearchCandidates) + [syncedLate]
    let payload = try JSONEncoder().encode(
      records.map { record in
        [
          "trackName": record.trackName ?? "",
          "artistName": record.artistName ?? "",
          "plainLyrics": record.plainLyrics ?? "",
          "syncedLyrics": record.syncedLyrics ?? "",
        ]
      }
    )
    let transport = MockTransport { url, _ in
      if url.path == "/api/get" {
        return LyricsHTTPResponse(statusCode: 404, data: Data())
      }
      return LyricsHTTPResponse(statusCode: 200, data: payload)
    }
    let result = try await LRCLIBClient(transport: transport).fetchLyrics(for: query)
    #expect(result == .plain(["Plain candidate"]))
  }

  @Test func fetchLyricsPropagatesRateLimitServerErrorOversizedAndMalformedPayloads() async throws {
    let query = try #require(LyricsTrackQuery(title: "Song", artist: "Band"))

    let rateLimited = MockTransport { _, _ in
      LyricsHTTPResponse(statusCode: 429, data: Data())
    }
    await #expect(throws: LRCLIBError.rateLimited) {
      try await LRCLIBClient(transport: rateLimited).fetchLyrics(for: query)
    }

    let serverError = MockTransport { _, _ in
      LyricsHTTPResponse(statusCode: 500, data: Data())
    }
    await #expect(throws: LRCLIBError.serverError(statusCode: 500)) {
      try await LRCLIBClient(transport: serverError).fetchLyrics(for: query)
    }

    let oversized = MockTransport { _, _ in
      LyricsHTTPResponse(
        statusCode: 200,
        data: Data(repeating: 0x20, count: LRCLIBSecurityPolicy.maximumResponseBytes + 1)
      )
    }
    await #expect(throws: LRCLIBError.responseTooLarge) {
      try await LRCLIBClient(transport: oversized).fetchLyrics(for: query)
    }

    let malformed = MockTransport { _, _ in
      LyricsHTTPResponse(statusCode: 200, data: Data("{not-json".utf8))
    }
    await #expect(throws: LRCLIBError.invalidPayload) {
      try await LRCLIBClient(transport: malformed).fetchLyrics(for: query)
    }
  }

  // MARK: - LyricsCache

  @Test func cachePersistsAcrossInstancesAndSupportsMemoryHits() async throws {
    let folder = try TemporaryFolder()
    let clock = FakeClock()
    let query = try #require(LyricsTrackQuery(title: "One", artist: "Artist", duration: 120))
    let content = LyricsContent.plain(["Line 1", "Line 2"])

    let cache1 = LyricsCache(directory: folder.url, now: { clock.now })
    await cache1.store(content, for: query)
    #expect(await cache1.load(for: query) == content)
    let stats1 = await cache1.stats()
    #expect(stats1.memoryCount == 1)
    #expect(stats1.diskCount == 1)
    #expect(stats1.memoryBytes > 0)
    #expect(stats1.diskBytes > 0)

    let cache2 = LyricsCache(directory: folder.url, now: { clock.now })
    #expect(await cache2.load(for: query) == content)
    let stats2 = await cache2.stats()
    #expect(stats2.memoryCount == 1)
    #expect(stats2.diskCount == 1)
  }

  @Test func cacheEvictsMemoryByCountAndByteBudget() async throws {
    let clock = FakeClock()
    let q1 = try #require(LyricsTrackQuery(title: "Track 1", artist: "A"))
    let q2 = try #require(LyricsTrackQuery(title: "Track 2", artist: "A"))
    let q3 = try #require(LyricsTrackQuery(title: "Track 3", artist: "A"))

    let countBounded = LyricsCache(maxMemoryEntries: 2, now: { clock.now })
    await countBounded.store(.plain(["1"]), for: q1)
    clock.advance(by: 1)
    await countBounded.store(.plain(["2"]), for: q2)
    clock.advance(by: 1)
    _ = await countBounded.load(for: q1)
    clock.advance(by: 1)
    await countBounded.store(.plain(["3"]), for: q3)

    #expect(await countBounded.load(for: q2) == nil)
    #expect(await countBounded.load(for: q1) == .plain(["1"]))
    #expect(await countBounded.load(for: q3) == .plain(["3"]))

    let largeLine = String(repeating: "x", count: 120)
    let byteBounded = LyricsCache(maxMemoryEntries: 10, maxMemoryBytes: 320, now: { clock.now })
    await byteBounded.store(.plain([largeLine]), for: q1)
    clock.advance(by: 1)
    await byteBounded.store(.plain([largeLine]), for: q2)

    let byteStats = await byteBounded.stats()
    #expect(byteStats.memoryBytes <= 320)
    #expect(byteStats.memoryCount == 1)
    #expect(await byteBounded.load(for: q1) == nil)
    #expect(await byteBounded.load(for: q2) == .plain([largeLine]))
  }

  @Test func cacheEvictsDiskByCountAndByteBudget() async throws {
    let countFolder = try TemporaryFolder()
    let clock = FakeClock()
    let q1 = try #require(LyricsTrackQuery(title: "Disk 1", artist: "A"))
    let q2 = try #require(LyricsTrackQuery(title: "Disk 2", artist: "A"))
    let q3 = try #require(LyricsTrackQuery(title: "Disk 3", artist: "A"))

    let countCache = LyricsCache(
      directory: countFolder.url,
      maxMemoryEntries: 0,
      maxDiskEntries: 2,
      now: { clock.now }
    )
    await countCache.store(.plain(["1"]), for: q1)
    clock.advance(by: 1)
    await countCache.store(.plain(["2"]), for: q2)
    clock.advance(by: 1)
    _ = await countCache.load(for: q1)
    clock.advance(by: 1)
    await countCache.store(.plain(["3"]), for: q3)

    let countStats = await countCache.stats()
    #expect(countStats.diskCount == 2)
    let freshCountReader = LyricsCache(directory: countFolder.url, now: { clock.now })
    #expect(await freshCountReader.load(for: q2) == nil)
    #expect(await freshCountReader.load(for: q1) == .plain(["1"]))
    #expect(await freshCountReader.load(for: q3) == .plain(["3"]))

    let byteFolder = try TemporaryFolder()
    let largeLine = String(repeating: "y", count: 140)
    let byteCache = LyricsCache(
      directory: byteFolder.url,
      maxMemoryEntries: 0,
      maxDiskEntries: 10,
      maxDiskBytes: 360,
      now: { clock.now }
    )
    await byteCache.store(.plain([largeLine]), for: q1)
    clock.advance(by: 1)
    await byteCache.store(.plain([largeLine]), for: q2)

    let byteStats = await byteCache.stats()
    #expect(byteStats.diskBytes <= 360)
    #expect(byteStats.diskCount == 1)
    let freshByteReader = LyricsCache(directory: byteFolder.url, now: { clock.now })
    #expect(await freshByteReader.load(for: q1) == nil)
    #expect(await freshByteReader.load(for: q2) == .plain([largeLine]))
  }

  @Test func cacheRejectsOversizedEntriesAndExpiresNotFound() async throws {
    let folder = try TemporaryFolder()
    let clock = FakeClock()
    let cache = LyricsCache(
      directory: folder.url,
      maxSingleEntryBytes: 256,
      notFoundTTL: 60,
      now: { clock.now }
    )

    let hugeQuery = try #require(LyricsTrackQuery(title: "Huge", artist: "A"))
    await cache.store(.plain([String(repeating: "z", count: 400)]), for: hugeQuery)
    #expect(await cache.load(for: hugeQuery) == nil)
    #expect(
      await cache.stats()
        == LyricsCache.Stats(
          memoryCount: 0,
          memoryBytes: 0,
          diskCount: 0,
          diskBytes: 0
        ))

    let missQuery = try #require(LyricsTrackQuery(title: "Missing", artist: "A"))
    await cache.store(.notFound, for: missQuery)
    clock.advance(by: 59)
    #expect(await cache.load(for: missQuery) == .notFound)

    clock.advance(by: 1)
    #expect(await cache.load(for: missQuery) == nil)

    let freshReader = LyricsCache(directory: folder.url, notFoundTTL: 60, now: { clock.now })
    #expect(await freshReader.load(for: missQuery) == nil)
  }

  @Test func cacheCleansCorruptAndMismatchedDiskEntries() async throws {
    let folder = try TemporaryFolder()
    let clock = FakeClock()
    let query = try #require(LyricsTrackQuery(title: "Corrupt", artist: "A"))
    let fileName = LyricsCache.cacheFileName(for: query.cacheKey)
    let cache = LyricsCache(directory: folder.url, now: { clock.now })

    try folder.write("{broken json", to: fileName)
    #expect(await cache.load(for: query) == nil)
    #expect(!folder.exists(fileName))

    let wrongSchema = """
      {
        "schemaVersion": 99,
        "cacheKey": "\(query.cacheKey)",
        "storedAt": 0,
        "lastAccessedAt": 0,
        "content": {"instrumental": {}}
      }
      """
    try folder.write(wrongSchema, to: fileName)
    #expect(await cache.load(for: query) == nil)
    #expect(!folder.exists(fileName))

    let wrongKey = """
      {
        "schemaVersion": 1,
        "cacheKey": "different-key",
        "storedAt": 0,
        "lastAccessedAt": 0,
        "content": {"instrumental": {}}
      }
      """
    try folder.write(wrongKey, to: fileName)
    #expect(await cache.load(for: query) == nil)
    #expect(!folder.exists(fileName))
  }

  @Test func selectBestMatchRequiresMatchingTitleButIgnoresQualifiers() throws {
    let query = try #require(
      LyricsTrackQuery(title: "Aurora (feat. Sky) - Remastered 2011", artist: "Nord", duration: 200)
    )
    func record(_ id: Int, title: String, lyrics: String) -> LRCLIBRecord {
      LRCLIBRecord(
        id: id,
        trackName: title,
        artistName: "Nord",
        albumName: nil,
        duration: 200,
        instrumental: false,
        plainLyrics: nil,
        syncedLyrics: lyrics
      )
    }

    let unrelated = record(1, title: "Totally Different", lyrics: "[00:01.00] Wrong song")
    #expect(LRCLIBClient.selectBestMatch(from: [unrelated], for: query) == .notFound)

    let sameSong = record(2, title: "Aurora [Live]", lyrics: "[00:01.00] Right song")
    guard
      case .synced(let synced) = LRCLIBClient.selectBestMatch(
        from: [unrelated, sameSong], for: query)
    else {
      Issue.record("Expected the matching title to win")
      return
    }
    #expect(synced.lines.map(\.text) == ["Right song"])
    let otherArtist = LRCLIBRecord(
      id: 3,
      trackName: "Aurora",
      artistName: "Someone Else",
      albumName: nil,
      duration: 400,
      instrumental: false,
      plainLyrics: "Wrong artist",
      syncedLyrics: nil
    )
    #expect(LRCLIBClient.selectBestMatch(from: [otherArtist], for: query) == .notFound)
    #expect(LRCLIBClient.normalizedTitleKey("Song - 2011 Remaster") == "song")
    #expect(LRCLIBClient.normalizedTitleKey("(Intro)") == "(intro)")
  }

  @Test func queryEncodingKeepsPlusAmpersandAndSemicolonLiteral() async throws {
    let query = try #require(
      LyricsTrackQuery(title: "C++ & Co; =x", artist: "Mike + The Mechanics", album: "A+")
    )
    let transport = MockTransport { _, _ in LyricsHTTPResponse(statusCode: 404, data: Data()) }
    _ = try await LRCLIBClient(transport: transport).fetchLyrics(for: query)
    let requests = await transport.requests
    let first = try #require(requests.first).url.absoluteString
    #expect(first.contains("track_name=C%2B%2B%20%26%20Co%3B%20%3Dx"))
    #expect(first.contains("artist_name=Mike%20%2B%20The%20Mechanics"))
    #expect(!first.contains("+"))
  }

  @Test func sanitizerKeepsZeroWidthNonJoinerAndFlattensLineBreaks() {
    #expect("می\u{200C}خواهم".sanitizedLyricText == "می\u{200C}خواهم")
    #expect("a\nb\u{2028}c".sanitizedLyricText == "a b c")
    #expect("x\u{202E}y".sanitizedLyricText == "xy")
  }

  @Test func cacheRejectsStructurallyInvalidDiskContent() async throws {
    let folder = try TemporaryFolder()
    let clock = FakeClock()
    let query = try #require(LyricsTrackQuery(title: "Tampered", artist: "A"))
    let fileName = LyricsCache.cacheFileName(for: query.cacheKey)
    let cache = LyricsCache(directory: folder.url, now: { clock.now })

    let tampered = """
      {
        "schemaVersion": 1,
        "cacheKey": "\(query.cacheKey)",
        "storedAt": \(clock.now.timeIntervalSinceReferenceDate),
        "lastAccessedAt": \(clock.now.timeIntervalSinceReferenceDate),
        "content": {"synced": {"_0": {"metadata": {}, "lines": [
          {"id": 0, "timestamp": 20, "text": "late"},
          {"id": 1, "timestamp": 5, "text": "out of order"}
        ]}}}
      }
      """
    try folder.write(tampered, to: fileName)
    #expect(await cache.load(for: query) == nil)
    #expect(!folder.exists(fileName))

    let valid = LyricsContent.synced(
      SyncedLyrics(lines: [LyricLine(id: 0, timestamp: 1, text: "ok")]))
    #expect(valid.isStructurallyValid)
    let hugeTimestamp = LyricsContent.synced(
      SyncedLyrics(lines: [LyricLine(id: 0, timestamp: 1e300, text: "x")]))
    #expect(!hugeTimestamp.isStructurallyValid)
  }

  @Test func cacheRefusesSymbolicLinkFilesAndDirectories() async throws {
    let folder = try TemporaryFolder()
    let clock = FakeClock()
    let query = try #require(LyricsTrackQuery(title: "Symlink", artist: "A"))
    let fileName = LyricsCache.cacheFileName(for: query.cacheKey)

    let outsideTarget = try folder.file("outside.json", "sensitive")
    let cacheDir = folder.url.appending(path: "cache", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
    let symlinkFile = cacheDir.appending(path: fileName, directoryHint: .notDirectory)
    try FileManager.default.createSymbolicLink(at: symlinkFile, withDestinationURL: outsideTarget)

    let cacheWithSymlinkFile = LyricsCache(
      directory: cacheDir,
      maxMemoryEntries: 0,
      now: { clock.now }
    )
    #expect(await cacheWithSymlinkFile.load(for: query) == nil)
    await cacheWithSymlinkFile.store(.instrumental, for: query)
    #expect(try folder.text("outside.json") == "sensitive")
    #expect(await cacheWithSymlinkFile.stats().diskCount == 0)

    let realDir = folder.url.appending(path: "real-dir", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: realDir, withIntermediateDirectories: true)
    let symlinkDir = folder.url.appending(path: "symlink-dir", directoryHint: .isDirectory)
    try FileManager.default.createSymbolicLink(at: symlinkDir, withDestinationURL: realDir)

    let cacheWithSymlinkDir = LyricsCache(directory: symlinkDir, now: { clock.now })
    await cacheWithSymlinkDir.store(.instrumental, for: query)
    #expect(try FileManager.default.contentsOfDirectory(atPath: realDir.path).isEmpty)
    #expect(await cacheWithSymlinkDir.stats().diskCount == 0)
  }

  @Test func cacheKeysAreCollisionResistantAndSafeFileNamesValidateStrictly() throws {
    let first = try #require(LyricsTrackQuery(title: "a|b", artist: "c"))
    let second = try #require(LyricsTrackQuery(title: "a", artist: "b|c"))
    #expect(first.cacheKey != second.cacheKey)
    #expect(
      LyricsCache.cacheFileName(for: first.cacheKey)
        != LyricsCache.cacheFileName(for: second.cacheKey)
    )

    let validName = LyricsCache.cacheFileName(for: first.cacheKey)
    #expect(LyricsCache.isSafeCacheFileName(validName))
    #expect(!LyricsCache.isSafeCacheFileName(validName.uppercased()))
    #expect(!LyricsCache.isSafeCacheFileName(String(validName.dropFirst())))
    #expect(!LyricsCache.isSafeCacheFileName("..\(String(validName.dropFirst(2)))"))
    let wrongSuffix = validName.replacingOccurrences(of: ".json", with: ".txt")
    #expect(!LyricsCache.isSafeCacheFileName(wrongSuffix))
    #expect(!LyricsCache.isSafeCacheFileName("g" + String(validName.dropFirst())))
  }

  @Test func cacheClearAndRemoveRespectSafetyBoundaries() async throws {
    let folder = try TemporaryFolder()
    let clock = FakeClock()
    let q1 = try #require(LyricsTrackQuery(title: "One", artist: "A"))
    let q2 = try #require(LyricsTrackQuery(title: "Two", artist: "A"))

    try folder.write("keep me", to: "notes.txt")
    let cache = LyricsCache(directory: folder.url, now: { clock.now })
    await cache.store(.plain(["1"]), for: q1)
    await cache.store(.plain(["2"]), for: q2)

    await cache.remove(for: q1)
    #expect(await cache.load(for: q1) == nil)
    #expect(await cache.load(for: q2) == .plain(["2"]))
    #expect(await cache.stats().diskCount == 1)

    await cache.clear()
    #expect(await cache.load(for: q2) == nil)
    #expect(
      await cache.stats()
        == LyricsCache.Stats(
          memoryCount: 0,
          memoryBytes: 0,
          diskCount: 0,
          diskBytes: 0
        ))
    #expect(folder.exists("notes.txt"))
  }
}
