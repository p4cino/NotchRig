#if os(macOS)
  import Foundation

  private enum ArtworkDownloader {
    static let maximumBytes = 10 * 1024 * 1024

    /// Refuses redirects that leave HTTPS.
    private final class HTTPSRedirectDelegate: NSObject, URLSessionTaskDelegate {
      func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
      ) {
        completionHandler(request.url?.scheme?.lowercased() == "https" ? request : nil)
      }
    }

    static let session: URLSession = {
      let configuration = URLSessionConfiguration.ephemeral
      configuration.urlCache = nil
      configuration.httpCookieStorage = nil
      configuration.httpShouldSetCookies = false
      configuration.timeoutIntervalForRequest = 15
      configuration.timeoutIntervalForResource = 30
      return URLSession(
        configuration: configuration, delegate: HTTPSRedirectDelegate(), delegateQueue: nil)
    }()

    static func fetch(_ url: URL) async throws -> Data {
      guard url.scheme?.lowercased() == "https" else { throw URLError(.unsupportedURL) }
      let (bytes, response) = try await session.bytes(from: url)
      guard let http = response as? HTTPURLResponse,
        http.statusCode == 200,
        http.url?.scheme?.lowercased() == "https"
      else {
        throw URLError(.badServerResponse)
      }
      if http.expectedContentLength > Int64(maximumBytes) {
        throw URLError(.dataLengthExceedsMaximum)
      }
      var data = Data()
      if http.expectedContentLength > 0 {
        data.reserveCapacity(Int(http.expectedContentLength))
      }
      for try await byte in bytes {
        if data.count == maximumBytes {
          throw URLError(.dataLengthExceedsMaximum)
        }
        data.append(byte)
      }
      return data
    }
  }

  extension MediaCoordinator {
    /// Creates a coordinator that downloads covers over HTTPS.
    public convenience init() {
      self.init { url in
        try await ArtworkDownloader.fetch(url)
      }
    }
  }
#endif
