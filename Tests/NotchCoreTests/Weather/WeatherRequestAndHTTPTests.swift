import Foundation
import Testing

@testable import PluginWeather

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

struct WeatherRequestTests {
  private func items(_ url: URL) throws -> [String: String] {
    let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
    return Dictionary(
      uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
  }

  @Test func coordinatesAreRoundedToTwoDecimals() throws {
    let coordinate = try #require(RoundedCoordinate(latitude: 52.520008, longitude: 13.404954))

    #expect(coordinate.latitude == 52.52)
    #expect(coordinate.longitude == 13.4)
    #expect(coordinate.latitudeText == "52.52")
    #expect(coordinate.longitudeText == "13.4")
    #expect(
      try #require(RoundedCoordinate(latitude: -33.8688, longitude: 151.2093)).latitudeText
        == "-33.87")
    #expect(
      try #require(RoundedCoordinate(latitude: -0.004, longitude: 0.004)).latitudeText == "0.0")
  }

  @Test(arguments: [
    (91.0, 0.0), (-91.0, 0.0), (0.0, 181.0), (0.0, -181.0), (Double.nan, 0.0),
    (0.0, Double.infinity), (Double.infinity, 0.0),
  ])
  func positionsOutsideTheGlobeAreRefused(latitude: Double, longitude: Double) {
    #expect(RoundedCoordinate(latitude: latitude, longitude: longitude) == nil)
  }

  @Test func aStoredCoordinateIsRoundedAgainWhenRead() throws {
    let json = Data(#"{"latitude": 52.123456, "longitude": 13.987654}"#.utf8)
    let coordinate = try JSONDecoder().decode(RoundedCoordinate.self, from: json)

    #expect(coordinate.latitude == 52.12)
    #expect(coordinate.longitude == 13.99)
    #expect(throws: DecodingError.self) {
      try JSONDecoder().decode(
        RoundedCoordinate.self, from: Data(#"{"latitude": 500, "longitude": 1}"#.utf8))
    }
  }

  @Test func theForecastRequestCarriesOnlyTheDocumentedItems() throws {
    let coordinate = try #require(RoundedCoordinate(latitude: 52.520008, longitude: 13.404954))
    let url = OpenMeteo.forecastURL(for: coordinate)
    let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))

    #expect(components.scheme == "https")
    #expect(components.host == "api.open-meteo.com")
    #expect(components.path == "/v1/forecast")
    #expect(components.user == nil && components.password == nil && components.port == nil)
    #expect(components.fragment == nil)
    let query = try items(url)
    // Exactly these names: nothing that identifies the user or the Mac can be added unnoticed.
    #expect(
      Set(query.keys) == [
        "latitude", "longitude", "current", "daily", "forecast_days", "timezone",
      ])
    #expect(query["latitude"] == "52.52")
    #expect(query["longitude"] == "13.4")
    #expect(query["timezone"] == "auto")
    #expect(query["forecast_days"] == "4")
    #expect(OpenMeteo.isAllowed(url))
  }

  @Test func theSearchRequestCarriesTheTypedTextAndFixedItems() throws {
    let url = try #require(OpenMeteo.geocodingURL(query: "  New   York "))
    let query = try items(url)

    #expect(url.host == "geocoding-api.open-meteo.com")
    #expect(url.path == "/v1/search")
    #expect(Set(query.keys) == ["name", "count", "language", "format"])
    #expect(query["name"] == "New York")
    #expect(query["language"] == "en")
    #expect(query["count"] == "8")
    #expect(OpenMeteo.isAllowed(url))
  }

  @Test func searchTextIsEncodedNotInterpreted() throws {
    let url = try #require(OpenMeteo.geocodingURL(query: "a&latitude=1#x?y"))
    let query = try items(url)

    #expect(query["name"] == "a&latitude=1#x?y")
    #expect(Set(query.keys) == ["name", "count", "language", "format"])
  }

  @Test func aPlusSignInACityNameIsNotReadAsASpace() throws {
    let url = try #require(OpenMeteo.geocodingURL(query: "A+B é"))

    #expect(url.absoluteString.contains("name=A%2BB%20%C3%A9&"))
    #expect(try items(url)["name"] == "A+B é")
  }

  @Test func tooShortAndTooLongSearchesAreNotSent() {
    #expect(OpenMeteo.geocodingURL(query: "") == nil)
    #expect(OpenMeteo.geocodingURL(query: " a ") == nil)
    #expect(OpenMeteo.geocodingURL(query: "ab") != nil)
    #expect(OpenMeteo.geocodingURL(query: String(repeating: "x", count: 81)) == nil)
    #expect(OpenMeteo.geocodingURL(query: String(repeating: "x", count: 80)) != nil)
  }

  @Test(arguments: [
    "http://api.open-meteo.com/v1/forecast",
    "https://api.open-meteo.com.evil.example/v1/forecast",
    "https://evilapi.open-meteo.com/v1/forecast",
    "https://open-meteo.com/v1/forecast",
    "https://api.open-meteo.com@evil.example/v1/forecast",
    "https://user:pass@api.open-meteo.com/v1/forecast",
    "https://api.open-meteo.com:8443/v1/forecast",
    "https://evil.example/https://api.open-meteo.com/",
    "ftp://api.open-meteo.com/",
    "file:///etc/passwd",
  ])
  func otherHostsSchemesAndCredentialsAreNotAllowed(text: String) throws {
    let url = try #require(URL(string: text))

    #expect(!OpenMeteo.isAllowed(url))
  }

  @Test func hostComparisonIgnoresCaseButNothingElse() throws {
    #expect(
      OpenMeteo.isAllowed(try #require(URL(string: "https://API.Open-Meteo.com/v1/forecast"))))
    #expect(
      OpenMeteo.isAllowed(
        try #require(URL(string: "https://geocoding-api.open-meteo.com/v1/search"))))
  }
}

struct WeatherHTTPSessionTests {
  private let now = Date(timeIntervalSinceReferenceDate: 1000)
  private let url = OpenMeteo.forecastURL(
    for: RoundedCoordinate(latitude: 52.52, longitude: 13.4) ?? fatalCoordinate())

  private func session(_ http: FakeWeatherHTTP) -> WeatherHTTPSession {
    WeatherHTTPSession(client: http)
  }

  @Test func sendsOnlyTheFixedHeadersAndTheDocumentedLimits() async throws {
    let http = FakeWeatherHTTP()
    _ = try await session(http).get(url, now: now)

    let request = try #require(http.requests.first)
    #expect(request.url == url)
    #expect(
      request.headers == [
        "User-Agent": "NotchHub", "Accept": "application/json", "Accept-Encoding": "identity",
        "Accept-Language": "en",
      ])
    #expect(request.timeout == 15)
    #expect(http.maxBytesSeen == [262_144])
  }

  @Test func refusesToSendWhatIsNotAllowed() async throws {
    let http = FakeWeatherHTTP()
    let bad = try #require(URL(string: "http://api.open-meteo.com/v1/forecast"))

    await #expect(throws: WeatherError.blockedRequest) {
      try await session(http).get(bad, now: now)
    }
    #expect(http.requestCount == 0)
  }

  @Test func refusesAnAnswerThatCameFromAnotherHost() async throws {
    let elsewhere = try #require(URL(string: "https://evil.example/v1/forecast"))
    let http = FakeWeatherHTTP(fallback: .response(.ok(WeatherFixtures.berlin, url: elsewhere)))

    await #expect(throws: WeatherError.blockedRequest) {
      try await session(http).get(url, now: now)
    }
  }

  @Test func refusesAnAnswerThatIsTooLarge() async throws {
    let big = String(repeating: " ", count: WeatherHTTPSession.maximumResponseBytes + 1)
    let http = FakeWeatherHTTP(fallback: .response(.ok(big)))

    await #expect(throws: WeatherError.responseTooLarge) {
      try await session(http).get(url, now: now)
    }
  }

  @Test(arguments: [
    (400, WeatherError.badRequest), (404, .server(status: 404)), (500, .server(status: 500)),
    (503, .server(status: 503)), (301, .server(status: 301)), (302, .server(status: 302)),
  ])
  func mapsStatusCodes(status: Int, expected: WeatherError) async throws {
    let http = FakeWeatherHTTP(fallback: .response(.status(status)))

    await #expect(throws: expected) { try await session(http).get(url, now: now) }
  }

  @Test func aRateLimitCarriesRetryAfterInSeconds() async throws {
    let http = FakeWeatherHTTP(fallback: .response(.status(429, headers: ["Retry-After": "120"])))

    await #expect(throws: WeatherError.rateLimited(until: now.addingTimeInterval(120))) {
      try await session(http).get(url, now: now)
    }
  }

  @Test func aRateLimitCarriesRetryAfterAsAnHttpDate() async throws {
    // 2001-01-01 00:00:00 GMT plus 1000 s of reference time is 00:16:40.
    let http = FakeWeatherHTTP(
      fallback: .response(.status(429, headers: ["retry-after": "Mon, 01 Jan 2001 00:20:00 GMT"])))

    await #expect(
      throws: WeatherError.rateLimited(until: Date(timeIntervalSinceReferenceDate: 1200))
    ) {
      try await session(http).get(url, now: now)
    }
  }

  @Test func aRateLimitWithoutAnyHintHasNoDate() async throws {
    for headers in [[String: String](), ["Retry-After": "soon"]] {
      let http = FakeWeatherHTTP(fallback: .response(.status(429, headers: headers)))

      await #expect(throws: WeatherError.rateLimited(until: nil)) {
        try await session(http).get(url, now: now)
      }
    }
  }

  @Test(arguments: [
    (URLError.Code.notConnectedToInternet, WeatherError.offline),
    (.networkConnectionLost, .offline), (.dnsLookupFailed, .offline), (.cannotFindHost, .offline),
    (.cannotConnectToHost, .offline), (.dataNotAllowed, .offline),
    (.timedOut, .timeout), (.secureConnectionFailed, .network), (.badServerResponse, .network),
  ])
  func classifiesTransportErrors(code: URLError.Code, expected: WeatherError) async throws {
    let http = FakeWeatherHTTP(fallback: .failure(URLError(code)))

    await #expect(throws: expected) { try await session(http).get(url, now: now) }
  }

  @Test func aCancelledTransferIsACancellationNotAnError() async throws {
    let http = FakeWeatherHTTP(fallback: .failure(URLError(.cancelled)))

    await #expect(throws: CancellationError.self) { try await session(http).get(url, now: now) }
  }

  @Test func unknownErrorsLoseTheirText() async throws {
    struct Leaky: Error { let text = "https://api.open-meteo.com/?latitude=52.52" }
    let http = FakeWeatherHTTP(fallback: .failure(Leaky()))

    await #expect(throws: WeatherError.network) { try await session(http).get(url, now: now) }
  }

  @Test func errorMessagesNeverCarryRequestDetails() {
    let errors: [WeatherError] = [
      .offline, .timeout, .network, .rateLimited(until: nil), .server(status: 500), .badRequest,
      .badResponse, .responseTooLarge, .blockedRequest,
    ]
    for error in errors {
      #expect(!error.message.contains("open-meteo"))
      #expect(!error.message.contains("52."))
    }
  }
}

/// A position that is always valid, for static test data.
private func fatalCoordinate() -> RoundedCoordinate {
  guard let coordinate = RoundedCoordinate(latitude: 0, longitude: 0) else {
    preconditionFailure("0, 0 is on the globe")
  }
  return coordinate
}
