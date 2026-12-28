#if os(macOS)
  import Darwin
  import Foundation
  import Synchronization

  /// Ephemeral, HTTPS-only `URLSession` downloader that validates every redirect hop against
  /// `VoiceModelRedirectPolicy`, streams bytes straight to disk without buffering the model in RAM,
  /// and enforces `model.exactBytes` as a hard cap.
  final class URLSessionVoiceModelDownloader: VoiceModelDownloader, Sendable {
    private static let progressStepBytes: Int64 = 256 * 1024

    private let activeTransfers = Mutex<[String: ActiveTransfer]>([:])

    private final class ActiveTransfer: Sendable {
      let cancelHandler: @Sendable () -> Void

      init(cancelHandler: @escaping @Sendable () -> Void) {
        self.cancelHandler = cancelHandler
      }

      func cancel() {
        cancelHandler()
      }
    }

    func download(
      _ model: VoiceModelSpec,
      to destinationPartURL: URL,
      onProgress: @escaping @Sendable (_ bytesReceived: Int64) -> Void
    ) async throws {
      guard VoiceModelRedirectPolicy.isAllowedDownloadURL(model.downloadURL) else {
        throw VoiceModelError.invalidURL
      }

      let config = URLSessionConfiguration.ephemeral
      config.urlCache = nil
      config.httpCookieStorage = nil
      config.httpShouldSetCookies = false
      config.urlCredentialStorage = nil
      config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
      config.timeoutIntervalForRequest = 60
      config.timeoutIntervalForResource = 1800
      config.waitsForConnectivity = false
      config.tlsMinimumSupportedProtocolVersion = .TLSv12

      let queue = OperationQueue()
      queue.name = "dev.notchhub.voice-capture.model-download"
      queue.maxConcurrentOperationCount = 1

      var request = URLRequest(url: model.downloadURL)
      request.httpMethod = "GET"
      request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
      request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData

      let transferID = model.id

      try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation {
          (continuation: CheckedContinuation<Void, any Error>) in
          let delegate = StreamDelegate(
            model: model,
            destinationPartURL: destinationPartURL,
            onProgress: onProgress,
            continuation: continuation,
            onFinished: { [weak self] in
              _ = self?.activeTransfers.withLock { $0.removeValue(forKey: transferID) }
            }
          )
          let session = URLSession(configuration: config, delegate: delegate, delegateQueue: queue)
          let dataTask = session.dataTask(with: request)
          delegate.attach(session: session, task: dataTask)

          let transfer = ActiveTransfer {
            delegate.cancelSynchronously()
          }
          let alreadyCancelled = activeTransfers.withLock { transfers -> Bool in
            if Task.isCancelled { return true }
            transfers[transferID] = transfer
            return false
          }

          if alreadyCancelled {
            delegate.failBeforeStart(VoiceModelError.cancelled)
          } else {
            dataTask.resume()
          }
        }
      } onCancel: {
        cancel(modelID: transferID)
      }
    }

    func cancel(modelID: String) {
      let transfer = activeTransfers.withLock { $0.removeValue(forKey: modelID) }
      transfer?.cancel()
    }

    /// Serializes URLSession callbacks on a single-threaded `OperationQueue` while guarding
    /// cross-thread cancellation and continuation completion under `Mutex`.
    private final class StreamDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
      private struct State {
        var fd: Int32 = -1
        var bytesWritten: Int64 = 0
        var lastReportedBytes: Int64 = 0
        var terminalError: (any Error)?
        var didComplete = false
        var session: URLSession?
        var task: URLSessionDataTask?
      }

      private let model: VoiceModelSpec
      private let destinationPartURL: URL
      private let onProgress: @Sendable (_ bytesReceived: Int64) -> Void
      private let continuation: CheckedContinuation<Void, any Error>
      private let onFinished: @Sendable () -> Void
      private let state = Mutex(State())

      init(
        model: VoiceModelSpec,
        destinationPartURL: URL,
        onProgress: @escaping @Sendable (_ bytesReceived: Int64) -> Void,
        continuation: CheckedContinuation<Void, any Error>,
        onFinished: @escaping @Sendable () -> Void
      ) {
        self.model = model
        self.destinationPartURL = destinationPartURL
        self.onProgress = onProgress
        self.continuation = continuation
        self.onFinished = onFinished
      }

      func attach(session: URLSession, task: URLSessionDataTask) {
        state.withLock { s in
          s.session = session
          s.task = task
        }
      }

      func failBeforeStart(_ error: VoiceModelError) {
        let shouldResume = state.withLock { s -> (Bool, URLSession?) in
          guard !s.didComplete else { return (false, nil) }
          s.didComplete = true
          s.terminalError = error
          let session = s.session
          s.session = nil
          s.task = nil
          return (true, session)
        }
        guard shouldResume.0 else { return }
        shouldResume.1?.invalidateAndCancel()
        onFinished()
        continuation.resume(throwing: error)
      }

      func cancelSynchronously() {
        let (session, task) = state.withLock { s -> (URLSession?, URLSessionDataTask?) in
          if s.terminalError == nil {
            s.terminalError = VoiceModelError.cancelled
          }
          if s.fd >= 0 {
            close(s.fd)
            s.fd = -1
          }
          return (s.session, s.task)
        }
        task?.cancel()
        session?.invalidateAndCancel()
      }

      func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
      ) {
        guard let nextURL = request.url, VoiceModelRedirectPolicy.isAllowedDownloadURL(nextURL)
        else {
          let host = request.url?.host ?? "unknown"
          failAndCancel(VoiceModelError.redirectRejected(host), session: session, task: task)
          completionHandler(nil)
          return
        }

        // Preserve identity encoding and strip any implicit credentials/cookies on redirect.
        var sanitized = URLRequest(url: nextURL)
        sanitized.httpMethod = "GET"
        sanitized.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        sanitized.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        completionHandler(sanitized)
      }

      func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
      ) {
        guard let http = response as? HTTPURLResponse else {
          failAndCancel(
            VoiceModelError.network("Unexpected non-HTTP response."),
            session: session,
            task: dataTask
          )
          completionHandler(.cancel)
          return
        }

        if let finalURL = http.url, !VoiceModelRedirectPolicy.isAllowedDownloadURL(finalURL) {
          failAndCancel(
            VoiceModelError.redirectRejected(finalURL.host ?? "unknown"),
            session: session,
            task: dataTask
          )
          completionHandler(.cancel)
          return
        }

        guard http.statusCode == 200 else {
          failAndCancel(
            VoiceModelError.httpStatus(http.statusCode),
            session: session,
            task: dataTask
          )
          completionHandler(.cancel)
          return
        }

        let expectedLength = http.expectedContentLength
        if expectedLength != NSURLSessionTransferSizeUnknown && expectedLength != model.exactBytes {
          failAndCancel(
            VoiceModelError.sizeMismatch(expected: model.exactBytes, actual: expectedLength),
            session: session,
            task: dataTask
          )
          completionHandler(.cancel)
          return
        }

        let fd = open(
          destinationPartURL.path,
          O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC,
          0o600
        )
        guard fd >= 0 else {
          let err: VoiceModelError =
            errno == EEXIST
            ? .fileIO("Temporary download file already exists.")
            : .fileIO(String(cString: strerror(errno)))
          failAndCancel(err, session: session, task: dataTask)
          completionHandler(.cancel)
          return
        }
        _ = fchmod(fd, 0o600)

        let shouldCancel = state.withLock { s -> Bool in
          if s.terminalError != nil {
            close(fd)
            return true
          }
          s.fd = fd
          return false
        }
        if shouldCancel {
          completionHandler(.cancel)
        } else {
          completionHandler(.allow)
        }
      }

      func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive data: Data
      ) {
        guard !data.isEmpty else { return }

        enum ChunkAction {
          case ok(reportBytes: Int64?)
          case ignore
          case fail(VoiceModelError)
        }

        let action = state.withLock { s -> ChunkAction in
          guard s.terminalError == nil, s.fd >= 0 else { return .ignore }
          let nextTotal = s.bytesWritten &+ Int64(data.count)
          guard nextTotal >= s.bytesWritten, nextTotal <= model.exactBytes else {
            let err = VoiceModelError.sizeMismatch(expected: model.exactBytes, actual: nextTotal)
            s.terminalError = err
            close(s.fd)
            s.fd = -1
            return .fail(err)
          }

          let wrote = data.withUnsafeBytes { bytes -> Bool in
            guard let base = bytes.baseAddress else { return true }
            return WhisperTempFileManager.writeAll(fd: s.fd, buffer: base, count: bytes.count)
          }
          guard wrote else {
            let err = VoiceModelError.fileIO("Failed writing downloaded data to disk.")
            s.terminalError = err
            close(s.fd)
            s.fd = -1
            return .fail(err)
          }

          s.bytesWritten = nextTotal
          if nextTotal - s.lastReportedBytes >= URLSessionVoiceModelDownloader.progressStepBytes
            || nextTotal == model.exactBytes
          {
            s.lastReportedBytes = nextTotal
            return .ok(reportBytes: nextTotal)
          }
          return .ok(reportBytes: nil)
        }

        switch action {
        case .ok(let reportBytes):
          if let reportBytes { onProgress(reportBytes) }
        case .ignore:
          break
        case .fail:
          dataTask.cancel()
          session.invalidateAndCancel()
        }
      }

      func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: (any Error)?
      ) {
        let outcome = state.withLock {
          s -> (completed: Bool, error: (any Error)?, session: URLSession?) in
          if s.fd >= 0 {
            close(s.fd)
            s.fd = -1
          }
          guard !s.didComplete else { return (true, nil, nil) }
          s.didComplete = true
          let storedSession = s.session
          s.session = nil
          s.task = nil

          if let recorded = s.terminalError {
            return (false, recorded, storedSession)
          }
          if let error {
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
              return (false, VoiceModelError.cancelled, storedSession)
            }
            return (false, VoiceModelError.network(error.localizedDescription), storedSession)
          }
          if s.bytesWritten != model.exactBytes {
            return (
              false,
              VoiceModelError.sizeMismatch(expected: model.exactBytes, actual: s.bytesWritten),
              storedSession
            )
          }
          return (false, nil, storedSession)
        }

        guard !outcome.completed else { return }
        outcome.session?.finishTasksAndInvalidate()
        onFinished()
        if let finalError = outcome.error {
          continuation.resume(throwing: finalError)
        } else {
          continuation.resume(returning: ())
        }
      }

      private func failAndCancel(
        _ error: VoiceModelError,
        session: URLSession,
        task: URLSessionTask
      ) {
        state.withLock { s in
          if s.terminalError == nil {
            s.terminalError = error
          }
          if s.fd >= 0 {
            close(s.fd)
            s.fd = -1
          }
        }
        task.cancel()
        session.invalidateAndCancel()
      }
    }
  }
#endif
