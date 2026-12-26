import Foundation

/// Host, transport, and payload limits enforced on every LRCLIB request.
enum LRCLIBSecurityPolicy {
  static let allowedHost = "lrclib.net"
  static let maximumResponseBytes = 512 * 1024
  static let maximumQueryFieldLength = 300

  static func isAllowedRequestURL(_ url: URL) -> Bool {
    guard hasSafeSchemeAndAuthority(url),
      let host = url.host?.lowercased(),
      host == allowedHost
    else {
      return false
    }
    return true
  }

  static func shouldAllowRedirect(to url: URL?) -> Bool {
    guard let url,
      hasSafeSchemeAndAuthority(url),
      let host = url.host?.lowercased()
    else {
      return false
    }
    return host == allowedHost
      || (host.hasSuffix(".\(allowedHost)") && host.count > allowedHost.count + 1)
  }

  private static func hasSafeSchemeAndAuthority(_ url: URL) -> Bool {
    guard url.scheme?.lowercased() == "https",
      url.user == nil,
      url.password == nil,
      url.port == nil || url.port == 443
    else {
      return false
    }
    if let components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
      guard components.percentEncodedUser == nil,
        components.percentEncodedPassword == nil
      else {
        return false
      }
    }
    return true
  }
}

/// JSON record returned by LRCLIB `/api/get` and `/api/search`.
struct LRCLIBRecord: Decodable, Equatable, Sendable {
  let id: Int?
  let trackName: String?
  let artistName: String?
  let albumName: String?
  let duration: Double?
  let instrumental: Bool?
  let plainLyrics: String?
  let syncedLyrics: String?
}

/// Stateless LRCLIB client supporting `/api/get` exact lookup with `/api/search` fallback.
struct LRCLIBClient: Sendable {
  static let userAgent = "NotchHub/1.0 (https://github.com/p4cino/cmw-ai-apple)"
  static let maximumSearchCandidates = 50

  private static let requestHeaders: [String: String] = [
    "Accept": "application/json",
    "User-Agent": userAgent,
  ]

  private let transport: any LyricsHTTPTransport

  init(transport: any LyricsHTTPTransport) {
    self.transport = transport
  }

  func fetchLyrics(for query: LyricsTrackQuery) async throws -> LyricsContent {
    let trackName = query.title.truncatedLyric(
      to: LRCLIBSecurityPolicy.maximumQueryFieldLength,
      marker: ""
    )
    let artistName = query.artist.truncatedLyric(
      to: LRCLIBSecurityPolicy.maximumQueryFieldLength,
      marker: ""
    )
    let albumName = query.album.truncatedLyric(
      to: LRCLIBSecurityPolicy.maximumQueryFieldLength,
      marker: ""
    )

    if !query.artist.isEmpty {
      var items = [
        URLQueryItem(name: "track_name", value: trackName),
        URLQueryItem(name: "artist_name", value: artistName),
      ]
      if !albumName.isEmpty {
        items.append(URLQueryItem(name: "album_name", value: albumName))
      }
      if let duration = query.durationSeconds {
        items.append(URLQueryItem(name: "duration", value: String(duration)))
      }

      let url = try buildURL(path: "/api/get", queryItems: items)
      let response = try await transport.get(url, headers: Self.requestHeaders)
      switch response.statusCode {
      case 200:
        try validatePayloadSize(response.data)
        let record = try decodePayload(LRCLIBRecord.self, from: response.data)
        let content = Self.content(from: record)
        if content != .notFound {
          return content
        }
      case 404:
        break
      case 429:
        throw LRCLIBError.rateLimited
      default:
        throw LRCLIBError.serverError(statusCode: response.statusCode)
      }
    }

    try Task.checkCancellation()

    var searchItems = [URLQueryItem(name: "track_name", value: trackName)]
    if !artistName.isEmpty {
      searchItems.append(URLQueryItem(name: "artist_name", value: artistName))
    }
    let searchURL = try buildURL(path: "/api/search", queryItems: searchItems)
    let searchResponse = try await transport.get(searchURL, headers: Self.requestHeaders)
    switch searchResponse.statusCode {
    case 200:
      try validatePayloadSize(searchResponse.data)
      let records = try decodePayload([LRCLIBRecord].self, from: searchResponse.data)
      let candidates = Array(records.prefix(Self.maximumSearchCandidates))
      return Self.selectBestMatch(from: candidates, for: query)
    case 404:
      return .notFound
    case 429:
      throw LRCLIBError.rateLimited
    default:
      throw LRCLIBError.serverError(statusCode: searchResponse.statusCode)
    }
  }

  static func content(from record: LRCLIBRecord) -> LyricsContent {
    if let syncedRaw = record.syncedLyrics, let synced = LRCParser.parse(syncedRaw) {
      return .synced(synced)
    }
    if record.instrumental == true {
      return .instrumental
    }
    if let plainRaw = record.plainLyrics {
      let lines = LRCParser.parsePlain(plainRaw)
      return !lines.isEmpty ? .plain(lines) : .notFound
    }
    return .notFound
  }

  static func selectBestMatch(
    from records: [LRCLIBRecord],
    for query: LyricsTrackQuery
  ) -> LyricsContent {
    let normalizedTitle = normalizedTitleKey(query.title)
    let normalizedArtist = query.artist.lowercased()
    let normalizedAlbum = query.album.lowercased()

    var best: (score: Int, content: LyricsContent)?

    for record in records {
      let candidateContent = content(from: record)
      guard candidateContent != .notFound else { continue }
      // Never accept a candidate for a different song, however well it scores otherwise.
      guard let recordTrack = record.trackName,
        normalizedTitleKey(recordTrack) == normalizedTitle
      else { continue }

      var score = 0
      if let queryDuration = query.durationSeconds,
        let recordDuration = record.duration,
        recordDuration.isFinite,
        recordDuration > 0
      {
        let diff = abs(Double(queryDuration) - recordDuration)
        if diff <= 2 {
          score += 40
        } else if diff <= 5 {
          score += 25
        } else if diff <= 15 {
          score += 10
        } else if diff > 30 {
          score -= 30
        }
      }

      if case .synced = candidateContent {
        score += 30
      }

      if !normalizedArtist.isEmpty {
        // A same-titled song by an unrelated artist is a different song.
        guard let recordArtist = record.artistName?.sanitizedLyricText.lowercased(),
          recordArtist.contains(normalizedArtist) || normalizedArtist.contains(recordArtist)
        else { continue }
        if recordArtist == normalizedArtist { score += 20 }
      }

      if !normalizedAlbum.isEmpty,
        let recordAlbum = record.albumName?.sanitizedLyricText.lowercased(),
        recordAlbum == normalizedAlbum
      {
        score += 5
      }

      guard score >= 0 else { continue }
      if best == nil || score > best!.score {
        best = (score, candidateContent)
      }
    }

    return best?.content ?? .notFound
  }

  /// Lowercased title without bracketed qualifiers ("(feat. X)", "[Live]") and trailing
  /// " - Remastered 2011"-style suffixes, so equivalent releases of one song compare equal.
  static func normalizedTitleKey(_ title: String) -> String {
    var result = ""
    var depth = 0
    for character in title.sanitizedLyricText.lowercased() {
      switch character {
      case "(", "[":
        depth += 1
      case ")", "]":
        depth = max(0, depth - 1)
      default:
        if depth == 0 { result.append(character) }
      }
    }
    if let range = result.range(of: " - ") {
      result = String(result[..<range.lowerBound])
    }
    let collapsed = result.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    // A title made only of qualifiers still has to compare against something.
    return collapsed.isEmpty ? title.sanitizedLyricText.lowercased() : collapsed
  }

  /// Percent-encodes everything except RFC 3986 unreserved characters so `+`, `&`, `;` and `=`
  /// in titles reach the server literally.
  static func encodedQuery(_ items: [URLQueryItem]) -> String {
    let unreserved = CharacterSet(
      charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
    func encode(_ text: String) -> String {
      text.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
    }
    return items.map { "\(encode($0.name))=\(encode($0.value ?? ""))" }.joined(separator: "&")
  }

  private func buildURL(path: String, queryItems: [URLQueryItem]) throws -> URL {
    var components = URLComponents()
    components.scheme = "https"
    components.host = LRCLIBSecurityPolicy.allowedHost
    components.path = path
    components.percentEncodedQuery = Self.encodedQuery(queryItems)
    guard let url = components.url, LRCLIBSecurityPolicy.isAllowedRequestURL(url) else {
      throw LRCLIBError.invalidURL
    }
    return url
  }

  private func validatePayloadSize(_ data: Data) throws {
    if data.count > LRCLIBSecurityPolicy.maximumResponseBytes {
      throw LRCLIBError.responseTooLarge
    }
  }

  private func decodePayload<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
    do {
      return try JSONDecoder().decode(type, from: data)
    } catch {
      throw LRCLIBError.invalidPayload
    }
  }
}
