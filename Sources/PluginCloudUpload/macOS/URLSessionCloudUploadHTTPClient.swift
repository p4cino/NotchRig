#if os(macOS)
  import Foundation
  import Synchronization

  /// Ephemeral, redirect-refusing, response-size-capped `URLSession` client with synchronous
  /// `cancelAll()` (`invalidateAndCancel()`).
  final class URLSessionCloudUploadHTTPClient: CloudUploadHTTPClient, Sendable {
    private struct ActiveRequest: Sendable {
      let session: URLSession
      let delegate: CappedUploadDelegate
    }

    private let activeRequests = Mutex<[UUID: ActiveRequest]>([:])

    deinit {
      cancelAll()
    }

    func send(
      _ request: URLRequest,
      body: Data,
      maxResponseBytes: Int
    ) async throws -> (Data, HTTPURLResponse) {
      // Defense-in-depth: enforce pinned HTTPS hosts at the transport layer too.
      guard
        CloudUploadHTTPSecurity.isAllowedURL(
          request.url,
          allowedHosts: CloudUploadConstants.allAllowedHTTPHosts
        )
      else {
        throw CloudUploadError.blockedRequest
      }

      let id = UUID()
      let delegate = CappedUploadDelegate(maxResponseBytes: maxResponseBytes)
      let configuration = URLSessionConfiguration.ephemeral
      configuration.timeoutIntervalForRequest = 60
      configuration.timeoutIntervalForResource = 300
      configuration.httpCookieStorage = nil
      configuration.urlCache = nil
      configuration.urlCredentialStorage = nil
      configuration.httpShouldSetCookies = false
      configuration.waitsForConnectivity = false

      let session = URLSession(
        configuration: configuration,
        delegate: delegate,
        delegateQueue: nil
      )
      activeRequests.withLock { $0[id] = ActiveRequest(session: session, delegate: delegate) }

      defer {
        let removed = activeRequests.withLock { $0.removeValue(forKey: id) }
        removed?.session.finishTasksAndInvalidate()
      }

      return try await withTaskCancellationHandler {
        try await delegate.perform(session: session, request: request, body: body)
      } onCancel: {
        let removed = activeRequests.withLock { $0.removeValue(forKey: id) }
        removed?.session.invalidateAndCancel()
        (removed?.delegate ?? delegate).finishIfPending(with: .failure(CloudUploadError.cancelled))
      }
    }

    func cancelAll() {
      let entries = activeRequests.withLock { dict -> [ActiveRequest] in
        let values = Array(dict.values)
        dict.removeAll()
        return values
      }
      for entry in entries {
        entry.session.invalidateAndCancel()
        entry.delegate.finishIfPending(with: .failure(CloudUploadError.cancelled))
      }
    }
  }

  /// Refuses every HTTP redirect and enforces the strict streaming response-byte cap.
  private final class CappedUploadDelegate: NSObject, URLSessionDataDelegate, Sendable {
    private struct State: Sendable {
      var response: HTTPURLResponse?
      var data = Data()
      var continuation: CheckedContinuation<(Data, HTTPURLResponse), any Error>?
      var finished = false
      var failure: (any Error)?
    }

    private let maxResponseBytes: Int
    private let state = Mutex(State())

    init(maxResponseBytes: Int) {
      self.maxResponseBytes = maxResponseBytes
    }

    func perform(
      session: URLSession,
      request: URLRequest,
      body: Data
    ) async throws -> (Data, HTTPURLResponse) {
      try await withCheckedThrowingContinuation { continuation in
        let earlyFailure: (any Error)? = state.withLock { s in
          if s.finished {
            return s.failure ?? CloudUploadError.cancelled
          }
          s.continuation = continuation
          return nil
        }
        if let earlyFailure {
          continuation.resume(throwing: earlyFailure)
          return
        }
        let task = session.uploadTask(with: request, from: body)
        task.resume()
      }
    }

    func finishIfPending(with result: Result<(Data, HTTPURLResponse), any Error>) {
      let continuation = state.withLock {
        s -> CheckedContinuation<(Data, HTTPURLResponse), any Error>? in
        if s.finished { return nil }
        s.finished = true
        if case .failure(let error) = result {
          s.failure = error
        }
        let cont = s.continuation
        s.continuation = nil
        return cont
      }
      guard let continuation else { return }
      switch result {
      case .success(let pair): continuation.resume(returning: pair)
      case .failure(let error): continuation.resume(throwing: error)
      }
    }

    func urlSession(
      _ session: URLSession,
      task: URLSessionTask,
      willPerformHTTPRedirection response: HTTPURLResponse,
      newRequest request: URLRequest,
      completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
      // Refuse every redirect so Bearer tokens can never be forwarded to another host.
      completionHandler(nil)
    }

    func urlSession(
      _ session: URLSession,
      dataTask: URLSessionDataTask,
      didReceive response: URLResponse,
      completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
      guard let httpResponse = response as? HTTPURLResponse else {
        finishIfPending(with: .failure(CloudUploadError.unreadableResponse))
        completionHandler(.cancel)
        return
      }
      guard
        CloudUploadHTTPSecurity.isAllowedURL(
          httpResponse.url,
          allowedHosts: CloudUploadConstants.allAllowedHTTPHosts
        )
      else {
        finishIfPending(with: .failure(CloudUploadError.blockedRequest))
        completionHandler(.cancel)
        return
      }
      if httpResponse.expectedContentLength > Int64(maxResponseBytes) {
        finishIfPending(with: .failure(CloudUploadError.responseTooLarge))
        completionHandler(.cancel)
        return
      }
      state.withLock { $0.response = httpResponse }
      completionHandler(.allow)
    }

    func urlSession(
      _ session: URLSession,
      dataTask: URLSessionDataTask,
      didReceive data: Data
    ) {
      let exceeded = state.withLock { s -> Bool in
        guard !s.finished else { return false }
        if s.data.count + data.count > maxResponseBytes {
          return true
        }
        s.data.append(data)
        return false
      }
      if exceeded {
        finishIfPending(with: .failure(CloudUploadError.responseTooLarge))
        dataTask.cancel()
      }
    }

    func urlSession(
      _ session: URLSession,
      task: URLSessionTask,
      didCompleteWithError error: (any Error)?
    ) {
      if let error {
        if let urlError = error as? URLError, urlError.code == .cancelled {
          finishIfPending(with: .failure(CloudUploadError.cancelled))
        } else {
          // Drop raw transport error to avoid leaking URLs or headers.
          finishIfPending(with: .failure(CloudUploadError.network))
        }
        return
      }
      let snapshot = state.withLock { s -> (Data, HTTPURLResponse)? in
        guard let response = s.response else { return nil }
        return (s.data, response)
      }
      if let snapshot {
        finishIfPending(with: .success(snapshot))
      } else {
        finishIfPending(with: .failure(CloudUploadError.unreadableResponse))
      }
    }
  }
#endif
