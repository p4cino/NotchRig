#if os(macOS)
  import Foundation
  import NotchHTTP

  private enum ArtworkDownloader {
    static let maximumBytes = 10 * 1024 * 1024

    static func fetch(_ url: URL) async throws -> Data {
      let policy = NotchHTTPPolicy(
        requireHTTPS: true,
        rejectCredentialsInURL: true,
        redirectPolicy: .httpsOnly,
        maxResponseBytes: maximumBytes,
        requestTimeout: 15,
        resourceTimeout: 30
      )
      var request = URLRequest(url: url)
      request.httpMethod = "GET"

      let (data, http): (Data, HTTPURLResponse)
      do {
        (data, http) = try await NotchHTTPClient.send(request, policy: policy)
      } catch NotchHTTPError.insecureURL {
        throw URLError(.unsupportedURL)
      } catch NotchHTTPError.disallowedHost, NotchHTTPError.invalidResponse {
        throw URLError(.badServerResponse)
      } catch NotchHTTPError.responseTooLarge {
        throw URLError(.dataLengthExceedsMaximum)
      }

      guard http.statusCode == 200, http.url?.scheme?.lowercased() == "https" else {
        throw URLError(.badServerResponse)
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
