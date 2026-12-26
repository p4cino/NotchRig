import Foundation
import Testing

@testable import PluginAIQuota

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

private let host = "api.example.com"

private func session(_ client: StubQuotaHTTPClient, secret: String = quotaSecret)
  -> QuotaHTTPSession
{
  QuotaHTTPSession(client: client, host: host, secret: secret)
}

private func url(_ text: String) throws -> URL { try #require(URL(string: text)) }

struct QuotaHTTPTests {
  @Test(arguments: [
    "http://api.example.com/usage",
    "https://evil.example.org/usage",
    "https://api.example.com.evil.org/usage",
    "https://user:pass@api.example.com/usage",
    "https://api.example.com:8443/usage",
    "ftp://api.example.com/usage",
    "file:///etc/passwd",
  ])
  func requestsOutsideTheFixedHTTPSHostAreNeverSent(_ text: String) async throws {
    let client = StubQuotaHTTPClient()
    await #expect(throws: QuotaError.blockedRequest) {
      try await session(client).get(try url(text), headers: [:], now: quotaNow)
    }
    #expect(await client.requests.isEmpty)
  }

  @Test func sendsOnlyToTheFixedHostAndKeepsTheKeyInTheHeader() async throws {
    let client = StubQuotaHTTPClient(json: "{}")
    _ = try await session(client).get(
      try url("https://API.example.com/usage?x=1"), headers: ["x-api-key": quotaSecret],
      now: quotaNow)
    let request = try #require(await client.requests.first)
    #expect(request.value(forHTTPHeaderField: "x-api-key") == quotaSecret)
    #expect(request.value(forHTTPHeaderField: "Accept-Encoding") == "identity")
    #expect(request.httpMethod == "GET")
    #expect(request.url?.absoluteString.contains(quotaSecret) == false)
  }

  @Test(arguments: [
    (401, QuotaError.unauthorized), (404, .notFound), (403, .forbidden),
  ])
  func mapsStatusCodes(_ status: Int, _ expected: QuotaError) async throws {
    let client = StubQuotaHTTPClient(json: "{}", status: status)
    await #expect(throws: expected) {
      try await session(client).get(
        try url("https://api.example.com/x"), headers: [:], now: quotaNow)
    }
  }

  @Test func retryAfterSecondsSetsTheEndOfARateLimit() async throws {
    let client = StubQuotaHTTPClient(json: "{}", status: 429, headers: ["Retry-After": "120"])
    await #expect(throws: QuotaError.rateLimited(until: quotaNow.addingTimeInterval(120))) {
      try await session(client).get(
        try url("https://api.example.com/x"), headers: [:], now: quotaNow)
    }
  }

  @Test func retryAfterAcceptsAnHTTPDate() async throws {
    // 2026-12-23T12:00:00Z is 1,798,027,200 seconds after the epoch.
    let client = StubQuotaHTTPClient(
      json: "{}", status: 429, headers: ["Retry-After": "Wed, 23 Dec 2026 12:00:00 GMT"])
    await #expect(
      throws: QuotaError.rateLimited(until: Date(timeIntervalSince1970: 1_798_027_200))
    ) {
      try await session(client).get(
        try url("https://api.example.com/x"), headers: [:],
        now: Date(timeIntervalSince1970: 1_798_000_000))
    }
  }

  @Test func aForbiddenAnswerWithAnExhaustedQuotaIsARateLimit() async throws {
    let reset = Int(quotaNow.timeIntervalSince1970) + 900
    let client = StubQuotaHTTPClient(
      json: "{}", status: 403,
      headers: ["x-ratelimit-remaining": "0", "x-ratelimit-reset": String(reset)])
    await #expect(
      throws: QuotaError.rateLimited(until: Date(timeIntervalSince1970: TimeInterval(reset)))
    ) {
      try await session(client).get(
        try url("https://api.example.com/x"), headers: [:], now: quotaNow)
    }
  }

  @Test func aTooManyRequestsAnswerWithoutHeadersStillBacksOff() async throws {
    let client = StubQuotaHTTPClient(json: "{}", status: 429)
    await #expect(throws: QuotaError.rateLimited(until: nil)) {
      try await session(client).get(
        try url("https://api.example.com/x"), headers: [:], now: quotaNow)
    }
  }

  @Test func redirectsAreErrorsNotFollowed() async throws {
    let client = StubQuotaHTTPClient(
      json: "", status: 302, headers: ["Location": "https://evil.example.org/"])
    await #expect(throws: QuotaError.server(status: 302, message: "")) {
      try await session(client).get(
        try url("https://api.example.com/x"), headers: [:], now: quotaNow)
    }
    #expect(await client.requests.count == 1)
  }

  @Test func oversizedBodiesAreRefused() async throws {
    let body = String(repeating: "a", count: QuotaHTTPSession.maximumResponseBytes + 1)
    let client = StubQuotaHTTPClient(json: body)
    await #expect(throws: QuotaError.responseTooLarge) {
      try await session(client).get(
        try url("https://api.example.com/x"), headers: [:], now: quotaNow)
    }
  }

  @Test func theKeyIsRedactedFromServerMessages() async throws {
    for body in [
      #"{"message":"Bad credentials \#(quotaSecret) rejected"}"#,
      #"{"error":{"message":"Bad credentials \#(quotaSecret) rejected"}}"#,
    ] {
      let client = StubQuotaHTTPClient(json: body, status: 500)
      do {
        _ = try await session(client).get(
          try url("https://api.example.com/x"), headers: [:], now: quotaNow)
        Issue.record("expected a failure")
      } catch let error as QuotaError {
        #expect(!error.description.contains(quotaSecret))
        #expect(error.description.contains("•••"))
      }
    }
  }

  @Test func aKeySplitByInvisibleCharactersIsRedactedToo() async throws {
    // Removing the invisible characters would otherwise put the key back together.
    let split = "sk-ant-\u{200B}admin01-\u{202E}SECRETSECRET"
    let client = StubQuotaHTTPClient(json: #"{"message":"\#(split)"}"#, status: 500)
    do {
      _ = try await session(client).get(
        try url("https://api.example.com/x"), headers: [:], now: quotaNow)
      Issue.record("expected a failure")
    } catch let error as QuotaError {
      #expect(!error.description.contains(quotaSecret))
      #expect(!error.description.contains("SECRETSECRET"))
    }
  }

  @Test func longServerMessagesAreCutAfterRedaction() async throws {
    let body = #"{"message":"\#(String(repeating: "x", count: 290))\#(quotaSecret)"}"#
    let client = StubQuotaHTTPClient(json: body, status: 500)
    do {
      _ = try await session(client).get(
        try url("https://api.example.com/x"), headers: [:], now: quotaNow)
      Issue.record("expected a failure")
    } catch let error as QuotaError {
      #expect(error.description.count <= 301)
      // A cut key would leave a readable fragment.
      #expect(!error.description.contains("sk-ant"))
    }
  }

  @Test func transportErrorsNeverEchoTheirText() async throws {
    let client = StubQuotaHTTPClient { request in
      throw URLError(
        .notConnectedToInternet,
        userInfo: [NSLocalizedDescriptionKey: "failed \(request.url!) \(quotaSecret)"])
    }
    do {
      _ = try await session(client).get(
        try url("https://api.example.com/x"), headers: [:], now: quotaNow)
      Issue.record("expected a failure")
    } catch let error as QuotaError {
      #expect(error == .network)
      #expect(!error.description.contains(quotaSecret))
    }
  }

  @Test func cancelledTransportBecomesCancellation() async throws {
    let client = StubQuotaHTTPClient { _ in throw URLError(.cancelled) }
    await #expect(throws: CancellationError.self) {
      try await session(client).get(
        try url("https://api.example.com/x"), headers: [:], now: quotaNow)
    }
  }
}
