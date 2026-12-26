#if os(macOS)
  import Foundation

  /// Ephemeral macOS `URLSession` transport enforcing LRCLIB HTTPS and size limits.
  struct URLSessionLyricsTransport: LyricsHTTPTransport {
    /// Refuses redirects that leave HTTPS or the `lrclib.net` domain.
    private final class HTTPSRedirectDelegate: NSObject, URLSessionTaskDelegate {
      func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
      ) {
        completionHandler(
          LRCLIBSecurityPolicy.shouldAllowRedirect(to: request.url) ? request : nil
        )
      }
    }

    func get(_ url: URL, headers: [String: String]) async throws -> LyricsHTTPResponse {
      guard url.scheme?.lowercased() == "https" else {
        throw LRCLIBError.nonHTTPSURL
      }
      guard LRCLIBSecurityPolicy.isAllowedRequestURL(url) else {
        throw LRCLIBError.invalidURL
      }

      let configuration = URLSessionConfiguration.ephemeral
      configuration.urlCache = nil
      configuration.httpCookieStorage = nil
      configuration.httpShouldSetCookies = false
      configuration.urlCredentialStorage = nil
      configuration.timeoutIntervalForRequest = 10
      configuration.timeoutIntervalForResource = 20

      let session = URLSession(
        configuration: configuration,
        delegate: HTTPSRedirectDelegate(),
        delegateQueue: nil
      )
      var finishedNormally = false
      defer {
        if finishedNormally {
          session.finishTasksAndInvalidate()
        } else {
          session.invalidateAndCancel()
        }
      }

      var request = URLRequest(url: url)
      request.httpMethod = "GET"
      for (header, value) in headers {
        request.setValue(value, forHTTPHeaderField: header)
      }

      do {
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else {
          throw LRCLIBError.networkFailed
        }
        guard LRCLIBSecurityPolicy.shouldAllowRedirect(to: http.url) else {
          if http.url?.scheme?.lowercased() != "https" {
            throw LRCLIBError.nonHTTPSURL
          }
          throw LRCLIBError.invalidURL
        }
        if http.expectedContentLength > Int64(LRCLIBSecurityPolicy.maximumResponseBytes) {
          throw LRCLIBError.responseTooLarge
        }

        var data = Data()
        if http.expectedContentLength > 0 {
          data.reserveCapacity(
            min(Int(http.expectedContentLength), LRCLIBSecurityPolicy.maximumResponseBytes)
          )
        }
        for try await byte in bytes {
          if data.count == LRCLIBSecurityPolicy.maximumResponseBytes {
            throw LRCLIBError.responseTooLarge
          }
          data.append(byte)
        }

        finishedNormally = true
        return LyricsHTTPResponse(statusCode: http.statusCode, data: data)
      } catch is CancellationError {
        throw CancellationError()
      } catch let error as URLError where error.code == .cancelled {
        throw CancellationError()
      } catch let error as LRCLIBError {
        throw error
      } catch {
        throw LRCLIBError.networkFailed
      }
    }
  }
#endif
