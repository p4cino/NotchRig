import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// Why a request produced no weather. The messages never contain a URL, a header or text from
/// the server.
enum WeatherError: Error, Hashable, Sendable {
  case offline
  case timeout
  case network
  case rateLimited(until: Date?)
  case server(status: Int)
  /// The server rejected the request itself (HTTP 400).
  case badRequest
  /// The answer is not what Open-Meteo documents, or holds nothing usable.
  case badResponse
  case responseTooLarge
  /// The request would have gone to a host, scheme or port that is not allowed.
  case blockedRequest

  var message: String {
    switch self {
    case .offline: L10n.string("No internet connection.")
    case .timeout: L10n.string("The weather service did not answer in time.")
    case .network: L10n.string("The weather service could not be reached.")
    case .rateLimited: L10n.string("The weather service asks for a pause.")
    case .server: L10n.string("The weather service is having trouble.")
    case .badRequest, .badResponse, .responseTooLarge:
      L10n.string("The weather service sent an answer that could not be read.")
    case .blockedRequest: L10n.string("The request was blocked.")
    }
  }

  var isOffline: Bool { self == .offline }
}

struct WeatherHTTPRequest: Hashable, Sendable {
  let url: URL
  let headers: [String: String]
  let timeout: TimeInterval
}

struct WeatherHTTPResponse: Sendable {
  let status: Int
  /// Header names in lower case.
  let headers: [String: String]
  /// Where the answer finally came from. A client that follows redirects reports the last URL.
  let url: URL?
  let body: Data

  init(status: Int, headers: [String: String] = [:], url: URL? = nil, body: Data = Data()) {
    self.status = status
    self.headers = Dictionary(
      headers.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { first, _ in first })
    self.url = url
    self.body = body
  }
}

/// Sends HTTP requests. The app uses URLSession; the tests use a fake.
protocol WeatherHTTPClient: Sendable {
  /// Does not follow redirects. Throws `WeatherError.responseTooLarge` as soon as the body is
  /// longer than `maxBytes`, without buffering more than that, and honors cancellation.
  func send(_ request: WeatherHTTPRequest, maxBytes: Int) async throws -> WeatherHTTPResponse
}

/// Every rule an Open-Meteo request and its answer must pass, whatever the client does.
struct WeatherHTTPSession: Sendable {
  /// A forecast is a few kilobytes and eight geocoding rows are about the same.
  static let maximumResponseBytes = 262_144
  static let timeout: TimeInterval = 15
  static let userAgent = "NotchHub"

  let client: any WeatherHTTPClient

  /// GETs `url` and returns the body of a successful answer.
  ///
  /// Throws `WeatherError`, or `CancellationError` when the surrounding task is cancelled.
  func get(_ url: URL, now: Date) async throws -> Data {
    guard OpenMeteo.isAllowed(url) else { throw WeatherError.blockedRequest }
    let request = WeatherHTTPRequest(
      url: url,
      headers: [
        "User-Agent": Self.userAgent,
        "Accept": "application/json",
        // No compression, so the byte cap counts what was actually sent.
        "Accept-Encoding": "identity",
        // Pinned: the system would otherwise send the user's language list.
        "Accept-Language": "en",
      ],
      timeout: Self.timeout)

    let response: WeatherHTTPResponse
    do {
      response = try await client.send(request, maxBytes: Self.maximumResponseBytes)
    } catch is CancellationError {
      throw CancellationError()
    } catch let error as WeatherError {
      throw error
    } catch let error as URLError {
      throw Self.classify(error)
    } catch {
      // The underlying error may echo the URL, so its text is dropped on purpose.
      throw WeatherError.network
    }
    try Task.checkCancellation()
    // A client that followed a redirect must not have left the allowed hosts.
    if let final = response.url, !OpenMeteo.isAllowed(final) { throw WeatherError.blockedRequest }
    guard response.body.count <= Self.maximumResponseBytes else {
      throw WeatherError.responseTooLarge
    }
    switch response.status {
    case 200..<300:
      return response.body
    case 429:
      throw WeatherError.rateLimited(until: Self.retryDate(response, now: now))
    case 400:
      throw WeatherError.badRequest
    default:
      throw WeatherError.server(status: response.status)
    }
  }

  static func classify(_ error: URLError) -> any Error {
    switch error.code {
    case .cancelled:
      return CancellationError()
    case .timedOut:
      return WeatherError.timeout
    case .notConnectedToInternet, .networkConnectionLost, .dnsLookupFailed, .cannotFindHost,
      .cannotConnectToHost, .dataNotAllowed, .internationalRoamingOff:
      return WeatherError.offline
    default:
      return WeatherError.network
    }
  }

  /// `Retry-After` is a number of seconds or an HTTP date. Absent or unreadable is `nil`.
  static func retryDate(_ response: WeatherHTTPResponse, now: Date) -> Date? {
    guard let value = response.headers["retry-after"]?.trimmingCharacters(in: .whitespaces) else {
      return nil
    }
    if let seconds = Int(value) {
      return now.addingTimeInterval(TimeInterval(max(seconds, 0)))
    }
    return httpDate(value).map { max($0, now) }
  }

  private static func httpDate(_ text: String) -> Date? {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(identifier: "GMT")
    formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
    return formatter.date(from: text)
  }
}
