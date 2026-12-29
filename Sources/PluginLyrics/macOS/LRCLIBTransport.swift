#if os(macOS)
  import Foundation
  import NotchHTTP

  /// Ephemeral macOS transport enforcing LRCLIB HTTPS, subdomain redirect, and size limits.
  struct URLSessionLyricsTransport: LyricsHTTPTransport {
    func get(_ url: URL, headers: [String: String]) async throws -> LyricsHTTPResponse {
      guard url.scheme?.lowercased() == "https" else {
        throw LRCLIBError.nonHTTPSURL
      }
      guard LRCLIBSecurityPolicy.isAllowedRequestURL(url) else {
        throw LRCLIBError.invalidURL
      }

      var request = URLRequest(url: url)
      request.httpMethod = "GET"
      for (header, value) in headers {
        request.setValue(value, forHTTPHeaderField: header)
      }

      let policy = NotchHTTPPolicy(
        requireHTTPS: true,
        rejectCredentialsInURL: true,
        redirectPolicy: .httpsOnly,
        maxResponseBytes: LRCLIBSecurityPolicy.maximumResponseBytes,
        requestTimeout: 10,
        resourceTimeout: 20
      )

      do {
        let (data, http) = try await NotchHTTPClient.send(
          request,
          policy: policy,
          validateRedirect: { LRCLIBSecurityPolicy.shouldAllowRedirect(to: $0) }
        )
        return LyricsHTTPResponse(statusCode: http.statusCode, data: data)
      } catch is CancellationError {
        throw CancellationError()
      } catch let error as URLError where error.code == .cancelled {
        throw CancellationError()
      } catch let error as LRCLIBError {
        throw error
      } catch let error as NotchHTTPError {
        switch error {
        case .insecureURL:
          throw LRCLIBError.nonHTTPSURL
        case .disallowedHost:
          throw LRCLIBError.invalidURL
        case .responseTooLarge:
          throw LRCLIBError.responseTooLarge
        case .invalidResponse, .unavailable:
          throw LRCLIBError.networkFailed
        }
      } catch {
        throw LRCLIBError.networkFailed
      }
    }
  }
#endif
