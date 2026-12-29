import Foundation
import NotchPluginSDK
import Observation

/// Fetches raw community plugin catalog JSON bytes from a remote HTTPS endpoint.
public protocol ExternalPluginCatalogFetching: Sendable {
  func fetchCatalog(from url: URL) async throws -> Data
}

/// Network and response validation failures reported when fetching a remote plugin catalog.
public enum ExternalPluginCatalogClientError: Error, Equatable, Sendable, CustomStringConvertible {
  case insecureURL(URL)
  case invalidResponse
  case unexpectedStatusCode(Int)
  case responseTooLarge(Int)
  case unavailable

  public var description: String {
    switch self {
    case .insecureURL(let url):
      "Catalog URL must use HTTPS without embedded credentials: \(url.absoluteString)"
    case .invalidResponse:
      "The catalog server returned an invalid HTTP response."
    case .unexpectedStatusCode(let code):
      "The catalog server returned HTTP \(code)."
    case .responseTooLarge(let limit):
      "Catalog response exceeded the \(limit)-byte limit."
    case .unavailable:
      "Catalog fetching is unavailable on this platform."
    }
  }
}

/// Shared constants for fetching the serverless Git-based community plugin catalog.
public enum ExternalPluginCatalogClient {
  public static let defaultCatalogURL = URL(
    string: "https://raw.githubusercontent.com/p4cino/cmw-ai-apple/main/Catalog/plugins.json")!
}

/// Fallback fetcher used on non-macOS platforms when no custom fetcher is injected.
public struct UnavailableExternalPluginCatalogFetcher: ExternalPluginCatalogFetching {
  public init() {}

  public func fetchCatalog(from url: URL) async throws -> Data {
    throw ExternalPluginCatalogClientError.unavailable
  }
}

#if os(macOS)
  /// Ephemeral, cookie-less, cache-less HTTPS fetcher that rejects non-HTTPS redirects and enforces
  /// the strict 256 KiB catalog size cap while streaming.
  public final class URLSessionExternalPluginCatalogFetcher: ExternalPluginCatalogFetching {
    private let maxBytes: Int

    public init(maxBytes: Int = ExternalPluginCatalog.maxCatalogBytes) {
      self.maxBytes = maxBytes
    }

    public func fetchCatalog(from url: URL) async throws -> Data {
      guard ExternalPluginCatalogLoader.isValidHTTPSURL(url) else {
        throw ExternalPluginCatalogClientError.insecureURL(url)
      }

      let configuration = URLSessionConfiguration.ephemeral
      configuration.urlCache = nil
      configuration.httpCookieStorage = nil
      configuration.httpShouldSetCookies = false
      configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
      configuration.timeoutIntervalForRequest = 15
      configuration.timeoutIntervalForResource = 30

      let redirectGuard = HTTPSRedirectGuard()
      let session = URLSession(
        configuration: configuration, delegate: redirectGuard, delegateQueue: nil)
      defer { session.finishTasksAndInvalidate() }

      var request = URLRequest(url: url)
      request.httpMethod = "GET"
      request.cachePolicy = .reloadIgnoringLocalCacheData
      request.setValue("application/json", forHTTPHeaderField: "Accept")

      let (bytes, response) = try await session.bytes(for: request)
      guard let httpResponse = response as? HTTPURLResponse else {
        throw ExternalPluginCatalogClientError.invalidResponse
      }
      if let finalURL = httpResponse.url, !ExternalPluginCatalogLoader.isValidHTTPSURL(finalURL) {
        throw ExternalPluginCatalogClientError.insecureURL(finalURL)
      }
      guard httpResponse.statusCode == 200 else {
        throw ExternalPluginCatalogClientError.unexpectedStatusCode(httpResponse.statusCode)
      }

      var buffer = Data()
      buffer.reserveCapacity(min(maxBytes, 16 * 1024))
      for try await byte in bytes {
        guard buffer.count < maxBytes else {
          throw ExternalPluginCatalogClientError.responseTooLarge(maxBytes)
        }
        buffer.append(byte)
      }
      return buffer
    }

    private final class HTTPSRedirectGuard: NSObject, URLSessionTaskDelegate, Sendable {
      func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
      ) {
        guard let destination = request.url,
          ExternalPluginCatalogLoader.isValidHTTPSURL(destination)
        else {
          completionHandler(nil)
          return
        }
        completionHandler(request)
      }
    }
  }
#endif

/// Opt-in, manually refreshed state store for the community plugin catalog.
///
/// Fetching **never** occurs automatically on `init` or view appearance; callers must invoke
/// ``refresh()`` in response to explicit user action.
@Observable
@MainActor
public final class ExternalPluginCatalogStore {
  public static let defaultCatalogURL = ExternalPluginCatalogClient.defaultCatalogURL

  public private(set) var catalog: ExternalPluginCatalog?
  public private(set) var isLoading = false
  public private(set) var errorMessage: String?
  public private(set) var lastRefreshedAt: Date?
  public var catalogURL: URL

  @ObservationIgnored private let fetcher: any ExternalPluginCatalogFetching
  @ObservationIgnored private let reservedIDsProvider: @MainActor () -> Set<PluginID>
  @ObservationIgnored private let hostSDKVersion: NotchPluginSDKVersion
  @ObservationIgnored private let now: @Sendable () -> Date

  public init(
    catalogURL: URL = defaultCatalogURL,
    fetcher: (any ExternalPluginCatalogFetching)? = nil,
    reservedIDsProvider: @escaping @MainActor () -> Set<PluginID> = { [] },
    hostSDKVersion: NotchPluginSDKVersion = .current,
    now: @escaping @Sendable () -> Date = Date.init
  ) {
    self.catalogURL = catalogURL
    #if os(macOS)
      self.fetcher = fetcher ?? URLSessionExternalPluginCatalogFetcher()
    #else
      self.fetcher = fetcher ?? UnavailableExternalPluginCatalogFetcher()
    #endif
    self.reservedIDsProvider = reservedIDsProvider
    self.hostSDKVersion = hostSDKVersion
    self.now = now
  }

  /// Explicitly fetches and validates the catalog at ``catalogURL``.
  public func refresh() async {
    guard !isLoading else { return }
    guard ExternalPluginCatalogLoader.isValidHTTPSURL(catalogURL) else {
      errorMessage = ExternalPluginCatalogClientError.insecureURL(catalogURL).description
      return
    }

    isLoading = true
    errorMessage = nil
    defer { isLoading = false }

    do {
      let data = try await fetcher.fetchCatalog(from: catalogURL)
      let decoded = try ExternalPluginCatalogLoader.decode(
        from: data,
        reservedIDs: reservedIDsProvider(),
        hostSDKVersion: hostSDKVersion
      )
      catalog = decoded
      lastRefreshedAt = now()
    } catch let error as ExternalPluginCatalogError {
      errorMessage = error.description
    } catch let error as ExternalPluginCatalogClientError {
      errorMessage = error.description
    } catch {
      errorMessage = error.localizedDescription
    }
  }
}
