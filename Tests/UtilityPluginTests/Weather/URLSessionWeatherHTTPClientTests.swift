#if os(macOS)
  import Foundation
  import Synchronization
  import Testing

  @testable import PluginWeather

  /// Runs the real client against a stubbed network, to prove what the fakes cannot: redirects are
  /// refused, the body is cut at the cap, and the request carries exactly the fixed headers.
  @Suite(.serialized)
  struct URLSessionWeatherHTTPClientTests {
    private let url = OpenMeteo.forecastURL(
      for: RoundedCoordinate(latitude: 52.52, longitude: 13.4) ?? .origin)

    private func client(_ stub: StubNetwork.Behavior) -> URLSessionWeatherHTTPClient {
      StubNetwork.behavior.withLock { $0 = stub }
      StubNetwork.seen.withLock { $0 = [] }
      return URLSessionWeatherHTTPClient(protocolClasses: [StubNetwork.self])
    }

    private func request(maxBytes: Int = 1000) -> WeatherHTTPRequest {
      WeatherHTTPRequest(
        url: url,
        headers: [
          "User-Agent": "NotchRig", "Accept": "application/json", "Accept-Encoding": "identity",
          "Accept-Language": "en",
        ], timeout: 5)
    }

    @Test func returnsStatusHeadersAndBody() async throws {
      let client = client(.answer(status: 200, headers: ["Retry-After": "5"], body: "{\"a\":1}"))

      let response = try await client.send(request(), maxBytes: 1000)

      #expect(response.status == 200)
      #expect(response.headers["retry-after"] == "5")
      #expect(String(decoding: response.body, as: UTF8.self) == "{\"a\":1}")
    }

    @Test func sendsExactlyTheFixedHeadersAndNoCookie() async throws {
      let client = client(.answer(status: 200, headers: [:], body: "{}"))

      _ = try await client.send(request(), maxBytes: 1000)

      let seen = try #require(StubNetwork.seen.withLock { $0.first })
      #expect(seen.value(forHTTPHeaderField: "User-Agent") == "NotchRig")
      #expect(seen.value(forHTTPHeaderField: "Accept-Language") == "en")
      #expect(seen.value(forHTTPHeaderField: "Accept") == "application/json")
      #expect(seen.value(forHTTPHeaderField: "Cookie") == nil)
      #expect(seen.value(forHTTPHeaderField: "Authorization") == nil)
      #expect(seen.value(forHTTPHeaderField: "Referer") == nil)
      #expect(seen.httpMethod == "GET")
      #expect(seen.httpBody == nil)
    }

    @Test func refusesToFollowARedirect() async throws {
      let client = client(.redirect(to: "https://evil.example/collect"))

      let response = try await client.send(request(), maxBytes: 1000)

      // The redirect itself is the answer; nothing was requested at the other host.
      #expect(response.status == 302)
      let hosts = StubNetwork.seen.withLock { $0.compactMap { $0.url?.host } }
      #expect(hosts == ["api.open-meteo.com"])
      #expect(response.url?.host == "api.open-meteo.com")
    }

    @Test func stopsReadingAtTheCap() async throws {
      let client = client(
        .answer(status: 200, headers: [:], body: String(repeating: "x", count: 5000)))

      await #expect(throws: WeatherError.responseTooLarge) {
        try await client.send(request(), maxBytes: 1000)
      }
    }

    @Test func refusesAnAnnouncedLengthOverTheCapBeforeReading() async throws {
      let client = client(
        .answer(status: 200, headers: ["Content-Length": "999999"], body: "short"))

      await #expect(throws: WeatherError.responseTooLarge) {
        try await client.send(request(), maxBytes: 1000)
      }
    }

    @Test func reportsATransportFailureAsAnURLError() async throws {
      let client = client(.fail(URLError(.notConnectedToInternet)))

      await #expect(throws: URLError.self) {
        try await client.send(request(), maxBytes: 1000)
      }
    }
  }

  extension RoundedCoordinate {
    fileprivate static var origin: RoundedCoordinate {
      guard let origin = RoundedCoordinate(latitude: 0, longitude: 0) else {
        preconditionFailure("0, 0 is on the globe")
      }
      return origin
    }
  }

  /// Answers every request itself, so no packet leaves the test.
  final class StubNetwork: URLProtocol {
    enum Behavior {
      case answer(status: Int, headers: [String: String], body: String)
      case redirect(to: String)
      case fail(URLError)
    }

    static let behavior = Mutex<Behavior>(.answer(status: 200, headers: [:], body: "{}"))
    static let seen = Mutex<[URLRequest]>([])

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
      Self.seen.withLock { $0.append(request) }
      guard let url = request.url else { return }
      switch Self.behavior.withLock({ $0 }) {
      case .answer(let status, let headers, let body):
        guard
          let response = HTTPURLResponse(
            url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)
        else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
      case .redirect(let target):
        guard let next = URL(string: target),
          let response = HTTPURLResponse(
            url: url, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: ["Location": target])
        else { return }
        client?.urlProtocol(
          self, wasRedirectedTo: URLRequest(url: next), redirectResponse: response)
        // What the system does when the delegate declines: the redirect is the final answer.
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
      case .fail(let error):
        client?.urlProtocol(self, didFailWithError: error)
      }
    }

    override func stopLoading() {}
  }
#endif
