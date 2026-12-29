import Foundation
import Testing

@testable import PluginMediaCore
@testable import PluginSpotify

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// The pure parts: PKCE material, the loopback request, token and queue parsing, host pinning.
struct SpotifyProtocolTests {
  private let clientID = SpotifyClientID(rawValue: spotifyTestClientID)!

  // MARK: PKCE

  @Test func verifierAndStateComeFromTheRandomSourceAndAreUnreservedText() throws {
    let authorization = try SpotifyAuthorization(
      clientID: clientID, redirectURI: "http://127.0.0.1:1/callback", random: SpotifyFakeRandom())
    let unreserved = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
    #expect((43...128).contains(authorization.verifier.count))
    #expect(authorization.state.count >= 32)
    #expect(authorization.verifier.allSatisfy(unreserved.contains))
    #expect(authorization.state.allSatisfy(unreserved.contains))
    #expect(authorization.verifier != authorization.state)
  }

  @Test func signInDoesNotStartWithoutSecureRandomNumbers() {
    for random in [SpotifyFakeRandom(failing: true), SpotifyFakeRandom(zeros: true)] {
      #expect(throws: SpotifyError.randomUnavailable) {
        try SpotifyAuthorization(clientID: clientID, redirectURI: "app:/", random: random)
      }
    }
  }

  @Test func scopesAreTheTwoThatReadingTheQueueNeeds() throws {
    #expect(
      SpotifyAuthorization.scopes == ["user-read-playback-state", "user-read-currently-playing"])
    let authorization = try SpotifyAuthorization(
      clientID: clientID, redirectURI: "http://127.0.0.1:1/callback", random: SpotifyFakeRandom())
    let url = try #require(authorization.authorizationURL { _ in Data(repeating: 1, count: 32) })
    #expect(SpotifyEndpoint.isPinned(url))
    let scope = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
      .first { $0.name == "scope" }?.value
    #expect(scope == "user-read-playback-state user-read-currently-playing")
    #expect(!url.absoluteString.contains("client_secret"))
  }

  @Test func onlyTheStateOfThisAttemptMatches() throws {
    let authorization = SpotifyAuthorization(
      clientID: clientID, redirectURI: "http://127.0.0.1:1/callback", verifier: "v", state: "s1")
    func url(_ query: String) throws -> URL {
      try #require(URL(string: "http://127.0.0.1:1/callback?\(query)"))
    }
    #expect(authorization.hasMatchingState(try url("code=c&state=s1")))
    #expect(!authorization.hasMatchingState(try url("code=c&state=s2")))
    #expect(!authorization.hasMatchingState(try url("code=c")))
    #expect(!authorization.hasMatchingState(try url("state=s1&state=s1")))
    #expect(!authorization.hasMatchingState(try url("state=")))
  }

  // MARK: Loopback request

  private func request(
    _ line: String, host: String? = "127.0.0.1:5000", extra: [String] = []
  ) -> Data {
    var lines = [line]
    if let host { lines.append("Host: \(host)") }
    lines += extra
    return Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
  }

  @Test func readsOnlyAGetOfTheCallbackPathForItsOwnHost() throws {
    let valid = SpotifyCallbackRequest.read(
      request("GET /callback?code=abc&state=xyz HTTP/1.1"), port: 5000)
    #expect(
      valid
        == .callback(try #require(URL(string: "http://127.0.0.1:5000/callback?code=abc&state=xyz")))
    )
    #expect(
      SpotifyCallbackRequest.read(request("GET /callback HTTP/1.0"), port: 5000)
        == .callback(try #require(URL(string: "http://127.0.0.1:5000/callback"))))

    func status(_ data: Data) -> SpotifyCallbackRequest.Reading {
      SpotifyCallbackRequest.read(data, port: 5000)
    }
    #expect(status(request("POST /callback?code=a HTTP/1.1")) == .rejected(status: 405))
    #expect(status(request("GET /other?code=a HTTP/1.1")) == .rejected(status: 404))
    #expect(status(request("GET /callback/extra HTTP/1.1")) == .rejected(status: 404))
    #expect(status(request("GET /callbackx HTTP/1.1")) == .rejected(status: 404))
    #expect(status(request("GET http://evil.test/callback HTTP/1.1")) == .rejected(status: 404))
    #expect(status(request("GET /callback?code=a HTTP/2")) == .rejected(status: 400))
    #expect(status(request("GET /callback?code=a")) == .rejected(status: 400))
    #expect(status(request("GET  /callback HTTP/1.1")) == .rejected(status: 400))
  }

  @Test func refusesRequestsThatAWebPageCouldHaveCausedThroughDNSRebinding() {
    func status(host: String?, extra: [String] = []) -> SpotifyCallbackRequest.Reading {
      SpotifyCallbackRequest.read(
        request("GET /callback?code=a HTTP/1.1", host: host, extra: extra), port: 5000)
    }
    #expect(status(host: "attacker.example:5000") == .rejected(status: 400))
    #expect(status(host: "127.0.0.1") == .rejected(status: 400))
    #expect(status(host: "127.0.0.1:5001") == .rejected(status: 400))
    #expect(status(host: "localhost:5000") == .rejected(status: 400))
    #expect(status(host: nil) == .rejected(status: 400))
    #expect(status(host: "127.0.0.1:5000", extra: ["Host: evil.test"]) == .rejected(status: 400))
  }

  @Test func waitsForTheWholeHeadAndBoundsItsSize() {
    let partial = Data("GET /callback?code=a HTTP/1.1\r\nHost: 127.0.0.1:5000\r\n".utf8)
    #expect(SpotifyCallbackRequest.read(partial, port: 5000) == .incomplete)
    let huge = Data(repeating: UInt8(ascii: "a"), count: SpotifyCallbackRequest.maximumHeadBytes)
    #expect(SpotifyCallbackRequest.read(huge, port: 5000) == .rejected(status: 431))
    let binary = Data([0xFF, 0xFE]) + Data("\r\n\r\n".utf8)
    #expect(SpotifyCallbackRequest.read(binary, port: 5000) == .rejected(status: 400))
  }

  @Test func answersCarryNothingFromTheRequest() throws {
    let ok = try #require(
      String(data: SpotifyCallbackRequest.response(status: 200), encoding: .utf8))
    #expect(ok.hasPrefix("HTTP/1.1 200 OK\r\n"))
    #expect(ok.contains("Cache-Control: no-store"))
    #expect(ok.contains("Referrer-Policy: no-referrer"))
    #expect(ok.contains("Connection: close"))
    let bad = try #require(
      String(data: SpotifyCallbackRequest.response(status: 404), encoding: .utf8))
    #expect(bad.hasPrefix("HTTP/1.1 404 Not Found\r\n"))
    #expect(SpotifyCallbackRequest.redirectURI(port: 49152) == "http://127.0.0.1:49152/callback")
  }

  // MARK: Host pinning

  @Test func onlyHttpsToTheTwoSpotifyHostsIsAllowed() throws {
    func allowed(_ text: String) -> Bool {
      URL(string: text).map(SpotifyEndpoint.isPinned) ?? false
    }
    #expect(allowed("https://accounts.spotify.com/api/token"))
    #expect(allowed("https://api.spotify.com/v1/me/player/queue"))
    #expect(allowed("https://API.Spotify.com/v1/me/player/queue"))
    #expect(!allowed("http://api.spotify.com/v1/me/player/queue"))
    #expect(!allowed("https://api.spotify.com.evil.test/v1"))
    #expect(!allowed("https://evil.test/api.spotify.com"))
    #expect(!allowed("https://user:pass@api.spotify.com/v1"))
    #expect(!allowed("https://api.spotify.com:8443/v1"))
    #expect(!allowed("https://open.spotify.com/"))
    #expect(!allowed("ftp://api.spotify.com/"))
  }

  @Test func transportBlocksOtherHostsAndAnswersFromOtherHosts() async throws {
    let http = SpotifyFakeHTTP()
    let transport = SpotifyTransport(client: http)
    var foreign = URLRequest(url: try #require(URL(string: "https://evil.test/v1/me/player/queue")))
    foreign.httpMethod = "GET"
    await #expect(throws: SpotifyError.blockedRequest) { try await transport.send(foreign) }
    #expect(await http.requests.isEmpty)

    await http.enqueue(
      "/v1/me/player/queue",
      SpotifyFakeHTTP.Answer(finalURL: URL(string: "https://evil.test/x")))
    let request = try #require(SpotifyTransport.queueRequest(accessToken: "t"))
    await #expect(throws: SpotifyError.blockedRequest) { try await transport.send(request) }
  }

  @Test func transportHidesNetworkErrorTextAndBoundsTheBody() async throws {
    let http = SpotifyFakeHTTP()
    let transport = SpotifyTransport(client: http)
    let request = try #require(SpotifyTransport.queueRequest(accessToken: "secret-token"))
    await http.enqueue(
      "/v1/me/player/queue", SpotifyFakeHTTP.Answer(failure: .notConnectedToInternet))
    await #expect(throws: SpotifyError.network) { try await transport.send(request) }

    let big = Data(repeating: 65, count: SpotifyTransport.maximumResponseBytes + 1)
    await http.enqueue("/v1/me/player/queue", SpotifyFakeHTTP.Answer(body: big))
    await #expect(throws: SpotifyError.responseTooLarge) { try await transport.send(request) }
  }

  @Test func requestsCarryNoSecretAndNoCookies() throws {
    let token = try #require(
      SpotifyTransport.tokenRequest(fields: [
        "grant_type": "authorization_code", "code": "a b&c=d", "client_id": spotifyTestClientID,
      ]))
    #expect(token.httpMethod == "POST")
    #expect(token.value(forHTTPHeaderField: "Authorization") == nil)
    #expect(!token.httpShouldHandleCookies)
    let body = String(decoding: token.httpBody ?? Data(), as: UTF8.self)
    #expect(body.contains("code=a%20b%26c%3Dd"))
    #expect(!body.contains("client_secret"))
    let queue = try #require(SpotifyTransport.queueRequest(accessToken: "tok"))
    #expect(queue.value(forHTTPHeaderField: "Authorization") == "Bearer tok")
    #expect(queue.url?.absoluteString == "https://api.spotify.com/v1/me/player/queue")
  }

  // MARK: Token response

  private func parse(_ json: String, previous: String? = nil) throws -> SpotifyTokens {
    try SpotifyTokenResponse.parse(
      Data(json.utf8), clientID: clientID, previousRefreshToken: previous,
      now: Date(timeIntervalSinceReferenceDate: 100))
  }

  @Test func readsAWellFormedTokenResponse() throws {
    let tokens = try parse(spotifyTokenJSON(expiresIn: 3600))
    #expect(tokens.accessToken == "access-1")
    #expect(tokens.refreshToken == "refresh-1")
    #expect(tokens.clientID == spotifyTestClientID)
    #expect(tokens.expiresAt == Date(timeIntervalSinceReferenceDate: 3700))
    #expect(try parse(spotifyTokenJSON(refresh: nil), previous: "old").refreshToken == "old")
    #expect(try parse(spotifyTokenJSON(type: "bearer")).accessToken == "access-1")
  }

  @Test func refusesAnythingThatIsNotAWellFormedTokenResponse() {
    let invalid = [
      "", "[]", "{}", "null", "{\"access_token\":1}",
      spotifyTokenJSON(type: "mac"),
      spotifyTokenJSON(expiresIn: 0),
      spotifyTokenJSON(expiresIn: 999_999),
      spotifyTokenJSON(access: ""),
      spotifyTokenJSON(access: "has space"),
      spotifyTokenJSON(access: "line\\nbreak"),
      spotifyTokenJSON(access: String(repeating: "a", count: 5000)),
      spotifyTokenJSON(refresh: nil),
      spotifyTokenJSON(refresh: ""),
    ]
    for json in invalid {
      #expect(throws: SpotifyError.malformedResponse, "\(json.prefix(60))") { try parse(json) }
    }
  }

  // MARK: Queue response

  @Test func readsTracksAndEpisodesAndSkipsWhatIsNotPlayable() throws {
    let json = """
      {"currently_playing":{"name":"now"},"queue":[
        {"type":"track","uri":"spotify:track:4uLU6hMCjMI75M1A2tKUQC","name":"One",
         "artists":[{"name":"A"},{"name":"B"}],"album":{"name":"LP"},"duration_ms":201000},
        {"type":"episode","uri":"spotify:episode:512ojhOuo1ktJprKbVcKyQ","name":"Talk",
         "show":{"name":"Show"},"duration_ms":600000},
        {"type":"track","uri":"spotify:local:a:b:c:100","name":"Local file"},
        {"type":"ad","uri":"spotify:ad:1","name":"Ad"},
        {"type":"track","uri":"spotify:track:bad id","name":"Space"},
        {"type":"track","uri":"spotify:track:4uLU6hMCjMI75M1A2tKUQC","name":""},
        null
      ]}
      """
    let tracks = try SpotifyQueueParser.parse(Data(json.utf8))
    #expect(tracks.map(\.title) == ["One", "Talk"])
    #expect(tracks[0].artist == "A, B")
    #expect(tracks[0].album == "LP")
    #expect(tracks[0].duration == 201)
    #expect(tracks[0].id == "spotify:track:4uLU6hMCjMI75M1A2tKUQC")
    #expect(tracks[1].artist == "Show")
  }

  @Test func refusesAQueueAnswerWithTheWrongShape() {
    for json in ["", "[]", "{}", "{\"queue\":null}", "{\"queue\":{}}", "{\"queue\":[1]}", "nope"] {
      #expect(throws: SpotifyError.malformedResponse, "\(json)") {
        try SpotifyQueueParser.parse(Data(json.utf8))
      }
    }
    #expect(throws: Never.self) { try SpotifyQueueParser.parse(Data("{\"queue\":[]}".utf8)) }
  }

  @Test func queueTextIsCleanedAndBounded() throws {
    let long = String(repeating: "x", count: 500)
    let json = """
      {"queue":[{"type":"track","uri":"spotify:track:abc","name":"  Hi\\u0000\\u202e there\\n ",
       "artists":[{"name":"\(long)"}]}]}
      """
    let track = try #require(try SpotifyQueueParser.parse(Data(json.utf8)).first)
    #expect(track.title == "Hi there")
    #expect(track.artist.count <= 201)
  }

  @Test func keepsAtMostTheListLimit() throws {
    let titles = (0..<120).map { "T\($0)" }
    let tracks = try SpotifyQueueParser.parse(Data(spotifyQueueJSON(titles).utf8))
    #expect(tracks.count == MediaSession.maximumUpNextCount)
    #expect(tracks.first?.title == "T0")
  }

  // MARK: Tokens

  @Test func tokenDescriptionsRedactSecrets() {
    let tokens = SpotifyTokens(
      clientID: spotifyTestClientID, accessToken: "secret-access", refreshToken: "secret-refresh",
      expiresAt: Date(timeIntervalSinceReferenceDate: 0))
    for text in [String(describing: tokens), String(reflecting: tokens), "\(tokens)"] {
      #expect(!text.contains("secret-access"))
      #expect(!text.contains("secret-refresh"))
    }
  }

  @Test func errorTextNeverEchoesAnything() {
    let errors: [SpotifyError] = [
      .notConfigured, .browserUnavailable, .listenerUnavailable, .timedOut, .accessDenied,
      .authorizationFailed, .randomUnavailable, .notConnected, .clientIDChanged,
      .reauthorizationRequired, .keychain, .blockedRequest, .network,
      .rateLimited(retryAfter: 5), .forbidden, .server(status: 502), .malformedResponse,
      .responseTooLarge,
    ]
    for error in errors {
      #expect(!String(describing: error).isEmpty)
      #expect(!String(describing: error).contains("502"))
    }
  }
}
