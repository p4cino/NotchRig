import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// Sends HTTP requests. Replaceable in tests.
protocol QuotaHTTPClient: Sendable {
  /// Throws `QuotaError.responseTooLarge` when the body is longer than `maxBytes`, without
  /// buffering more than that.
  func send(_ request: URLRequest, maxBytes: Int) async throws -> (Data, HTTPURLResponse)
}

/// One provider's connection: a fixed host, one secret, and the rules every response goes through.
struct QuotaHTTPSession: Sendable {
  /// Usage reports are small. Anything larger is not what the provider documents.
  static let maximumResponseBytes = 1_048_576

  let client: any QuotaHTTPClient
  /// The only host this session talks to.
  let host: String
  /// Removed from every message that comes back.
  let secret: String

  /// GETs `url` and returns the body of a successful answer.
  ///
  /// Throws `QuotaError`, or `CancellationError` when the surrounding task is cancelled.
  func get(
    _ url: URL, headers: [String: String], now: Date
  ) async throws -> (Data, HTTPURLResponse) {
    guard Self.isAllowed(url, host: host) else { throw QuotaError.blockedRequest }
    var request = URLRequest(url: url)
    request.httpMethod = "GET"
    for (name, value) in headers {
      request.setValue(value, forHTTPHeaderField: name)
    }
    request.setValue("NotchHub", forHTTPHeaderField: "User-Agent")
    // No compression: the byte cap then counts what was actually sent.
    request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")

    let result: (Data, HTTPURLResponse)
    do {
      result = try await client.send(request, maxBytes: Self.maximumResponseBytes)
    } catch is CancellationError {
      throw CancellationError()
    } catch let error as URLError where error.code == .cancelled {
      throw CancellationError()
    } catch let error as QuotaError {
      throw error
    } catch {
      // The underlying error may echo the URL or headers, so its text is dropped on purpose.
      throw QuotaError.network
    }
    let (data, response) = result
    guard data.count <= Self.maximumResponseBytes else { throw QuotaError.responseTooLarge }
    try Task.checkCancellation()
    switch response.statusCode {
    case 200..<300:
      return result
    case 401:
      throw QuotaError.unauthorized
    case 404:
      throw QuotaError.notFound
    case 429:
      throw QuotaError.rateLimited(until: Self.retryDate(response, now: now))
    case 403:
      guard Self.isLimit(response) else { throw QuotaError.forbidden }
      throw QuotaError.rateLimited(until: Self.retryDate(response, now: now))
    default:
      throw QuotaError.server(
        status: response.statusCode, message: serverMessage(from: data))
    }
  }

  /// HTTPS, the provider's own host, no credentials in the URL, the default port.
  static func isAllowed(_ url: URL, host: String) -> Bool {
    guard
      let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
      components.scheme == "https",
      components.host?.lowercased() == host,
      components.user == nil, components.password == nil, components.port == nil
    else { return false }
    return true
  }

  /// A 403 is a rate limit only when the service says so.
  private static func isLimit(_ response: HTTPURLResponse) -> Bool {
    response.value(forHTTPHeaderField: "retry-after") != nil
      || response.value(forHTTPHeaderField: "x-ratelimit-remaining") == "0"
  }

  /// When the service will answer again. `Retry-After` wins over the reset time of the window.
  static func retryDate(_ response: HTTPURLResponse, now: Date) -> Date? {
    if let value = response.value(forHTTPHeaderField: "retry-after")?
      .trimmingCharacters(in: .whitespaces)
    {
      if let seconds = Int(value) {
        return now.addingTimeInterval(TimeInterval(max(seconds, 0)))
      }
      if let date = httpDate(value) { return max(date, now) }
    }
    if let value = response.value(forHTTPHeaderField: "x-ratelimit-reset"),
      let seconds = Int(value)
    {
      return Date(timeIntervalSince1970: TimeInterval(seconds))
    }
    return nil
  }

  private static func httpDate(_ text: String) -> Date? {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(identifier: "GMT")
    formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
    return formatter.date(from: text)
  }

  /// The service's own explanation, if it sent one in the usual JSON shapes.
  private func serverMessage(from data: Data) -> String {
    guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      return ""
    }
    let message =
      (object["message"] as? String)
      ?? ((object["error"] as? [String: Any])?["message"] as? String) ?? ""
    // Sanitize first: removing invisible characters could otherwise reassemble a split key.
    return message.quotaSanitized.redactingSecret(secret).quotaTruncated(to: 300)
  }
}
