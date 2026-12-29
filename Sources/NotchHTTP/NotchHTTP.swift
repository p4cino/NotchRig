import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

#if os(macOS) || canImport(FoundationNetworking)
  import Synchronization
#endif

/// Controls how ``NotchHTTPClient`` handles HTTP `3xx` redirects.
public enum NotchHTTPRedirectPolicy: Equatable, Sendable {
  /// Refuses every redirect so headers such as `Authorization` can never be forwarded.
  case refuse
  /// Follows redirects only to `https://` URLs with a non-empty host and no embedded credentials.
  case httpsOnly
  /// Follows redirects only to `https://` URLs without embedded credentials whose lowercased host
  /// matches an entry in the provided set.
  case allowedHosts(Set<String>)
}

/// Security, timeout, caching, and response-size rules enforced by ``NotchHTTPClient``.
public struct NotchHTTPPolicy: Equatable, Sendable {
  /// Optional host allowlist matched case-insensitively against the URL host.
  public var allowedHosts: Set<String>?
  /// Requires `https://` when `true`. When `false`, still allows only `http://` or `https://`.
  public var requireHTTPS: Bool
  /// Rejects URLs containing user or password components (including percent-encoded forms).
  public var rejectCredentialsInURL: Bool
  /// Redirect handling policy. Defaults to ``NotchHTTPRedirectPolicy/refuse``.
  public var redirectPolicy: NotchHTTPRedirectPolicy
  /// Strict upper bound in bytes on buffered response bodies (or downloads without `exactBytes`).
  public var maxResponseBytes: Int
  /// Per-request idle timeout in seconds.
  public var requestTimeout: TimeInterval
  /// Overall resource transfer timeout in seconds.
  public var resourceTimeout: TimeInterval
  /// Opt-in flag indicating whether local-network requests are permitted by the caller.
  public var allowLocalNetwork: Bool
  /// Forwarded to `URLSessionConfiguration.waitsForConnectivity` on macOS.
  public var waitsForConnectivity: Bool
  /// Uses `.reloadIgnoringLocalAndRemoteCacheData` instead of `.reloadIgnoringLocalCacheData`.
  public var ignoreRemoteCache: Bool

  public init(
    allowedHosts: Set<String>? = nil,
    requireHTTPS: Bool = true,
    rejectCredentialsInURL: Bool = true,
    redirectPolicy: NotchHTTPRedirectPolicy = .refuse,
    maxResponseBytes: Int,
    requestTimeout: TimeInterval = 30,
    resourceTimeout: TimeInterval = 60,
    allowLocalNetwork: Bool = false,
    waitsForConnectivity: Bool = true,
    ignoreRemoteCache: Bool = false
  ) {
    self.allowedHosts = allowedHosts
    self.requireHTTPS = requireHTTPS
    self.rejectCredentialsInURL = rejectCredentialsInURL
    self.redirectPolicy = redirectPolicy
    self.maxResponseBytes = maxResponseBytes
    self.requestTimeout = requestTimeout
    self.resourceTimeout = resourceTimeout
    self.allowLocalNetwork = allowLocalNetwork
    self.waitsForConnectivity = waitsForConnectivity
    self.ignoreRemoteCache = ignoreRemoteCache
  }
}

/// Failures raised by ``NotchHTTPURLValidator`` and ``NotchHTTPClient``.
public enum NotchHTTPError: Error, Equatable, Sendable {
  case insecureURL(URL)
  case disallowedHost(String)
  case invalidResponse
  case responseTooLarge(limit: Int)
  case unavailable
}

/// Additional failures raised by ``NotchHTTPClient/download(_:policy:to:exactBytes:requiredStatusCode:progressStepBytes:transfer:validateRedirect:sanitizeRedirect:onProgress:)``.
public enum NotchHTTPDownloadError: Error, Equatable, Sendable {
  case unexpectedStatusCode(Int)
  case redirectRejected(String)
  case sizeMismatch(expected: Int64, actual: Int64)
  case fileAlreadyExists
  case fileIO(String)
  case network(String)
}

/// Cross-platform URL and redirect validator shared by every HTTP transport in Notch Hub.
public enum NotchHTTPURLValidator {
  /// Validates `url` against `policy` before sending a request or accepting a final response URL.
  public static func validate(_ url: URL, against policy: NotchHTTPPolicy) throws(NotchHTTPError) {
    guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
      throw .insecureURL(url)
    }
    let scheme = components.scheme?.lowercased()
    if policy.requireHTTPS {
      guard scheme == "https" else {
        throw .insecureURL(url)
      }
    } else {
      guard scheme == "https" || scheme == "http" else {
        throw .insecureURL(url)
      }
    }
    if policy.rejectCredentialsInURL, hasEmbeddedCredentials(url: url, components: components) {
      throw .insecureURL(url)
    }
    guard let rawHost = components.host, !rawHost.isEmpty else {
      throw .disallowedHost("")
    }
    if let urlHost = url.host, urlHost.lowercased() != rawHost.lowercased() {
      throw .disallowedHost(rawHost.lowercased())
    }
    let host = rawHost.lowercased()
    if let allowedHosts = policy.allowedHosts {
      guard !host.hasSuffix("."),
        allowedHosts.contains(where: { $0.lowercased() == host })
      else {
        throw .disallowedHost(host)
      }
    }
  }

  /// Returns whether a redirect to `url` is permitted under `policy.redirectPolicy`.
  ///
  /// Redirect targets in ``NotchHTTPRedirectPolicy/httpsOnly`` and
  /// ``NotchHTTPRedirectPolicy/allowedHosts(_:)`` must always use HTTPS, have a non-empty host,
  /// and contain no embedded credentials.
  public static func allowsRedirect(to url: URL, against policy: NotchHTTPPolicy) -> Bool {
    switch policy.redirectPolicy {
    case .refuse:
      return false
    case .httpsOnly:
      return isSafeHTTPSURL(url) != nil
    case .allowedHosts(let hosts):
      guard let host = isSafeHTTPSURL(url), !host.hasSuffix(".") else {
        return false
      }
      return hosts.contains(where: { $0.lowercased() == host })
    }
  }

  private static func isSafeHTTPSURL(_ url: URL) -> String? {
    guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
      components.scheme?.lowercased() == "https",
      !hasEmbeddedCredentials(url: url, components: components),
      let rawHost = components.host,
      !rawHost.isEmpty
    else {
      return nil
    }
    if let urlHost = url.host, urlHost.lowercased() != rawHost.lowercased() {
      return nil
    }
    return rawHost.lowercased()
  }

  private static func hasEmbeddedCredentials(url: URL, components: URLComponents) -> Bool {
    url.user != nil
      || url.password != nil
      || components.user != nil
      || components.password != nil
      || components.percentEncodedUser != nil
      || components.percentEncodedPassword != nil
  }
}

#if os(macOS) || canImport(FoundationNetworking)
  /// Race-free cancellation handle for an in-flight ``NotchHTTPClient`` request or download.
  ///
  /// Calling ``cancel()`` before a request starts aborts it immediately without opening a socket.
  public final class NotchHTTPTransferHandle: Sendable {
    private struct State: Sendable {
      var cancelled = false
      var onCancel: (@Sendable () -> Void)?
    }

    private let state = Mutex(State())

    public init() {}

    public var isCancelled: Bool {
      state.withLock { $0.cancelled }
    }

    /// Synchronously cancels the associated transfer (invoking `invalidateAndCancel()`).
    public func cancel() {
      let action = state.withLock { s -> (@Sendable () -> Void)? in
        guard !s.cancelled else { return nil }
        s.cancelled = true
        let callback = s.onCancel
        s.onCancel = nil
        return callback
      }
      action?()
    }

    fileprivate func attach(_ action: @escaping @Sendable () -> Void) -> Bool {
      let cancelledEarly = state.withLock { s -> Bool in
        if s.cancelled { return true }
        s.onCancel = action
        return false
      }
      if cancelledEarly {
        action()
        return false
      }
      return true
    }

    fileprivate func detach() {
      state.withLock { $0.onCancel = nil }
    }
  }

  /// Hardened ephemeral HTTP client enforcing URL validation, redirect policy, and response caps.
  public struct NotchHTTPClient: Sendable {
    /// Sends `request` over a fresh ephemeral, cookie-less, cache-less, credential-less session
    /// and reads at most `policy.maxResponseBytes` bytes from the response body.
    public static func send(
      _ request: URLRequest,
      policy: NotchHTTPPolicy,
      transfer: NotchHTTPTransferHandle? = nil,
      invalidateOnFinish: Bool = false,
      protocolClasses: [AnyClass]? = nil,
      validateRedirect: (@Sendable (URL) -> Bool)? = nil
    ) async throws -> (Data, HTTPURLResponse) {
      guard let url = request.url else {
        throw NotchHTTPError.invalidResponse
      }
      try NotchHTTPURLValidator.validate(url, against: policy)
      if let transfer, transfer.isCancelled {
        throw CancellationError()
      }

      let configuration = makeConfiguration(policy: policy, protocolClasses: protocolClasses)
      let delegate = RedirectDelegate(policy: policy, validateRedirect: validateRedirect)
      let session = URLSession(
        configuration: configuration, delegate: delegate, delegateQueue: nil)

      if let transfer, !transfer.attach({ session.invalidateAndCancel() }) {
        throw CancellationError()
      }

      defer {
        transfer?.detach()
        if invalidateOnFinish {
          session.invalidateAndCancel()
        } else {
          session.finishTasksAndInvalidate()
        }
      }

      #if os(macOS)
        let (bytes, response) = try await session.bytes(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
          throw NotchHTTPError.invalidResponse
        }
        try validateFinalURL(
          httpResponse.url,
          initialURL: url,
          policy: policy,
          validateRedirect: validateRedirect
        )
        if httpResponse.expectedContentLength > Int64(policy.maxResponseBytes) {
          throw NotchHTTPError.responseTooLarge(limit: policy.maxResponseBytes)
        }

        var data = Data()
        if httpResponse.expectedContentLength > 0 {
          data.reserveCapacity(
            min(Int(httpResponse.expectedContentLength), policy.maxResponseBytes)
          )
        }
        for try await byte in bytes {
          guard data.count < policy.maxResponseBytes else {
            throw NotchHTTPError.responseTooLarge(limit: policy.maxResponseBytes)
          }
          data.append(byte)
        }
        return (data, httpResponse)
      #else
        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
          throw NotchHTTPError.invalidResponse
        }
        try validateFinalURL(
          httpResponse.url,
          initialURL: url,
          policy: policy,
          validateRedirect: validateRedirect
        )
        if httpResponse.expectedContentLength > Int64(policy.maxResponseBytes)
          || data.count > policy.maxResponseBytes
        {
          throw NotchHTTPError.responseTooLarge(limit: policy.maxResponseBytes)
        }
        return (data, httpResponse)
      #endif
    }

    private static func makeConfiguration(
      policy: NotchHTTPPolicy,
      protocolClasses: [AnyClass]? = nil
    ) -> URLSessionConfiguration {
      let configuration = URLSessionConfiguration.ephemeral
      configuration.timeoutIntervalForRequest = policy.requestTimeout
      configuration.timeoutIntervalForResource = policy.resourceTimeout
      configuration.httpCookieStorage = nil
      configuration.httpShouldSetCookies = false
      configuration.urlCache = nil
      configuration.urlCredentialStorage = nil
      configuration.httpAdditionalHeaders = nil
      configuration.requestCachePolicy =
        policy.ignoreRemoteCache
        ? .reloadIgnoringLocalAndRemoteCacheData
        : .reloadIgnoringLocalCacheData
      #if os(macOS)
        configuration.waitsForConnectivity = policy.waitsForConnectivity
        configuration.tlsMinimumSupportedProtocolVersion = .TLSv12
      #endif
      if let protocolClasses {
        configuration.protocolClasses = protocolClasses
      }
      return configuration
    }

    private static func validateFinalURL(
      _ finalURL: URL?,
      initialURL: URL,
      policy: NotchHTTPPolicy,
      validateRedirect: (@Sendable (URL) -> Bool)?
    ) throws {
      guard let finalURL else { return }
      if finalURL == initialURL {
        try NotchHTTPURLValidator.validate(finalURL, against: policy)
        if let validateRedirect, !validateRedirect(finalURL) {
          throw NotchHTTPError.disallowedHost(finalURL.host ?? "")
        }
        return
      }
      guard NotchHTTPURLValidator.allowsRedirect(to: finalURL, against: policy) else {
        let components = URLComponents(url: finalURL, resolvingAgainstBaseURL: false)
        let hasCreds =
          finalURL.user != nil || finalURL.password != nil || components?.user != nil
          || components?.password != nil || components?.percentEncodedUser != nil
          || components?.percentEncodedPassword != nil
        if finalURL.scheme?.lowercased() != "https" || hasCreds {
          throw NotchHTTPError.insecureURL(finalURL)
        }
        throw NotchHTTPError.disallowedHost(finalURL.host ?? "")
      }
      if let validateRedirect, !validateRedirect(finalURL) {
        throw NotchHTTPError.disallowedHost(finalURL.host ?? "")
      }
    }

    private final class RedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
      private let policy: NotchHTTPPolicy
      private let validateRedirect: (@Sendable (URL) -> Bool)?

      init(policy: NotchHTTPPolicy, validateRedirect: (@Sendable (URL) -> Bool)?) {
        self.policy = policy
        self.validateRedirect = validateRedirect
      }

      func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
      ) {
        guard let destination = request.url,
          NotchHTTPURLValidator.allowsRedirect(to: destination, against: policy),
          validateRedirect?(destination) ?? true
        else {
          completionHandler(nil)
          return
        }
        completionHandler(request)
      }
    }
  }
#endif

#if os(macOS)
  import Darwin

  extension NotchHTTPClient {
    /// Streams `request` straight to `destination` without buffering the payload in RAM.
    ///
    /// Opens `destination` with `O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC` and mode
    /// `0o600`, enforces `policy.redirectPolicy` (plus optional `validateRedirect` /
    /// `sanitizeRedirect`), and bounds written bytes by `exactBytes` (when provided) or
    /// `policy.maxResponseBytes`.
    public static func download(
      _ request: URLRequest,
      policy: NotchHTTPPolicy,
      to destination: URL,
      exactBytes: Int64? = nil,
      requiredStatusCode: Int? = nil,
      progressStepBytes: Int64 = 256 * 1024,
      transfer: NotchHTTPTransferHandle? = nil,
      validateRedirect: (@Sendable (URL) -> Bool)? = nil,
      sanitizeRedirect: (@Sendable (URL) -> URLRequest)? = nil,
      onProgress: (@Sendable (Int64, Int64?) -> Void)? = nil
    ) async throws -> HTTPURLResponse {
      guard let url = request.url else {
        throw NotchHTTPError.invalidResponse
      }
      try NotchHTTPURLValidator.validate(url, against: policy)
      if let validateRedirect, !validateRedirect(url) {
        throw NotchHTTPError.disallowedHost(url.host ?? "")
      }
      if let transfer, transfer.isCancelled {
        throw CancellationError()
      }

      let configuration = makeConfiguration(policy: policy)
      let queue = OperationQueue()
      queue.name = "dev.notchhub.http.download"
      queue.maxConcurrentOperationCount = 1

      let delegate = DownloadDelegate(
        policy: policy,
        initialURL: url,
        destination: destination,
        exactBytes: exactBytes,
        requiredStatusCode: requiredStatusCode,
        progressStepBytes: max(1, progressStepBytes),
        validateRedirect: validateRedirect,
        sanitizeRedirect: sanitizeRedirect,
        onProgress: onProgress
      )
      let session = URLSession(
        configuration: configuration, delegate: delegate, delegateQueue: queue)

      if let transfer,
        !transfer.attach({
          session.invalidateAndCancel()
          delegate.finishIfPending(with: .failure(CancellationError()))
        })
      {
        session.invalidateAndCancel()
        delegate.finishIfPending(with: .failure(CancellationError()))
        throw CancellationError()
      }

      defer {
        transfer?.detach()
        session.finishTasksAndInvalidate()
      }

      return try await withTaskCancellationHandler {
        try await delegate.perform(session: session, request: request)
      } onCancel: {
        session.invalidateAndCancel()
        delegate.finishIfPending(with: .failure(CancellationError()))
      }
    }

    private final class DownloadDelegate: NSObject, URLSessionDataDelegate, Sendable {
      private struct State: Sendable {
        var fd: Int32 = -1
        var response: HTTPURLResponse?
        var expectedLength: Int64?
        var bytesWritten: Int64 = 0
        var lastReportedBytes: Int64 = 0
        var terminalError: (any Error)?
        var didComplete = false
        var continuation: CheckedContinuation<HTTPURLResponse, any Error>?
      }

      private let policy: NotchHTTPPolicy
      private let initialURL: URL
      private let destination: URL
      private let exactBytes: Int64?
      private let requiredStatusCode: Int?
      private let progressStepBytes: Int64
      private let validateRedirect: (@Sendable (URL) -> Bool)?
      private let sanitizeRedirect: (@Sendable (URL) -> URLRequest)?
      private let onProgress: (@Sendable (Int64, Int64?) -> Void)?
      private let state = Mutex(State())

      init(
        policy: NotchHTTPPolicy,
        initialURL: URL,
        destination: URL,
        exactBytes: Int64?,
        requiredStatusCode: Int?,
        progressStepBytes: Int64,
        validateRedirect: (@Sendable (URL) -> Bool)?,
        sanitizeRedirect: (@Sendable (URL) -> URLRequest)?,
        onProgress: (@Sendable (Int64, Int64?) -> Void)?
      ) {
        self.policy = policy
        self.initialURL = initialURL
        self.destination = destination
        self.exactBytes = exactBytes
        self.requiredStatusCode = requiredStatusCode
        self.progressStepBytes = progressStepBytes
        self.validateRedirect = validateRedirect
        self.sanitizeRedirect = sanitizeRedirect
        self.onProgress = onProgress
      }

      func perform(session: URLSession, request: URLRequest) async throws -> HTTPURLResponse {
        try await withCheckedThrowingContinuation { continuation in
          let earlyError: (any Error)? = state.withLock { s in
            if s.didComplete {
              return s.terminalError ?? CancellationError()
            }
            s.continuation = continuation
            return nil
          }
          if let earlyError {
            continuation.resume(throwing: earlyError)
            return
          }
          session.dataTask(with: request).resume()
        }
      }

      func finishIfPending(with result: Result<HTTPURLResponse, any Error>) {
        let continuation = state.withLock {
          s -> CheckedContinuation<HTTPURLResponse, any Error>? in
          if s.fd >= 0 {
            close(s.fd)
            s.fd = -1
          }
          if case .failure(let error) = result, s.terminalError == nil {
            s.terminalError = error
          }
          guard !s.didComplete else { return nil }
          s.didComplete = true
          let cont = s.continuation
          s.continuation = nil
          return cont
        }
        guard let continuation else { return }
        switch result {
        case .success(let response): continuation.resume(returning: response)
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
        guard let nextURL = request.url,
          NotchHTTPURLValidator.allowsRedirect(to: nextURL, against: policy),
          validateRedirect?(nextURL) ?? true
        else {
          let host = request.url?.host ?? "unknown"
          failAndCancel(
            NotchHTTPDownloadError.redirectRejected(host),
            session: session,
            task: task
          )
          completionHandler(nil)
          return
        }
        completionHandler(sanitizeRedirect?(nextURL) ?? request)
      }

      func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
      ) {
        guard let http = response as? HTTPURLResponse else {
          failAndCancel(
            NotchHTTPDownloadError.network("Unexpected non-HTTP response."),
            session: session,
            task: dataTask
          )
          completionHandler(.cancel)
          return
        }

        if let finalURL = http.url {
          do {
            try NotchHTTPClient.validateFinalURL(
              finalURL,
              initialURL: initialURL,
              policy: policy,
              validateRedirect: validateRedirect
            )
          } catch {
            failAndCancel(
              NotchHTTPDownloadError.redirectRejected(finalURL.host ?? "unknown"),
              session: session,
              task: dataTask
            )
            completionHandler(.cancel)
            return
          }
        }

        if let requiredStatusCode, http.statusCode != requiredStatusCode {
          failAndCancel(
            NotchHTTPDownloadError.unexpectedStatusCode(http.statusCode),
            session: session,
            task: dataTask
          )
          completionHandler(.cancel)
          return
        }

        let announcedLength = http.expectedContentLength
        if let exactBytes {
          if announcedLength != NSURLSessionTransferSizeUnknown && announcedLength != exactBytes {
            failAndCancel(
              NotchHTTPDownloadError.sizeMismatch(expected: exactBytes, actual: announcedLength),
              session: session,
              task: dataTask
            )
            completionHandler(.cancel)
            return
          }
        } else if announcedLength > Int64(policy.maxResponseBytes) {
          failAndCancel(
            NotchHTTPError.responseTooLarge(limit: policy.maxResponseBytes),
            session: session,
            task: dataTask
          )
          completionHandler(.cancel)
          return
        }

        let fd = open(
          destination.path,
          O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC,
          0o600
        )
        guard fd >= 0 else {
          let err: NotchHTTPDownloadError =
            errno == EEXIST
            ? .fileAlreadyExists
            : .fileIO(String(cString: strerror(errno)))
          failAndCancel(err, session: session, task: dataTask)
          completionHandler(.cancel)
          return
        }
        _ = fchmod(fd, 0o600)

        let totalForProgress: Int64? =
          announcedLength != NSURLSessionTransferSizeUnknown ? announcedLength : exactBytes
        let shouldCancel = state.withLock { s -> Bool in
          if s.terminalError != nil || s.didComplete {
            close(fd)
            return true
          }
          s.fd = fd
          s.response = http
          s.expectedLength = totalForProgress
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
          case ok(report: (Int64, Int64?)?)
          case ignore
          case fail(any Error)
        }

        let action = state.withLock { s -> ChunkAction in
          guard s.terminalError == nil, !s.didComplete, s.fd >= 0 else { return .ignore }
          let nextTotal = s.bytesWritten &+ Int64(data.count)
          let maxBytes = exactBytes ?? Int64(policy.maxResponseBytes)
          if nextTotal < s.bytesWritten || nextTotal > maxBytes {
            let err: any Error =
              exactBytes.map {
                NotchHTTPDownloadError.sizeMismatch(expected: $0, actual: nextTotal)
              }
              ?? NotchHTTPError.responseTooLarge(limit: policy.maxResponseBytes)
            s.terminalError = err
            close(s.fd)
            s.fd = -1
            return .fail(err)
          }

          let wrote = data.withUnsafeBytes { bytes -> Bool in
            guard let base = bytes.baseAddress else { return true }
            return Self.writeAll(fd: s.fd, buffer: base, count: bytes.count)
          }
          guard wrote else {
            let err = NotchHTTPDownloadError.fileIO("Failed writing downloaded data to disk.")
            s.terminalError = err
            close(s.fd)
            s.fd = -1
            return .fail(err)
          }

          s.bytesWritten = nextTotal
          let reachedExact = exactBytes.map { nextTotal == $0 } ?? false
          if nextTotal - s.lastReportedBytes >= progressStepBytes || reachedExact {
            s.lastReportedBytes = nextTotal
            return .ok(report: (nextTotal, s.expectedLength))
          }
          return .ok(report: nil)
        }

        switch action {
        case .ok(let report):
          if let (received, total) = report {
            onProgress?(received, total)
          }
        case .ignore:
          break
        case .fail(let error):
          dataTask.cancel()
          session.invalidateAndCancel()
          finishIfPending(with: .failure(error))
        }
      }

      func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: (any Error)?
      ) {
        let outcome = state.withLock { s -> Result<HTTPURLResponse, any Error> in
          if s.fd >= 0 {
            close(s.fd)
            s.fd = -1
          }
          if let recorded = s.terminalError {
            return .failure(recorded)
          }
          if let error {
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
              return .failure(CancellationError())
            }
            return .failure(NotchHTTPDownloadError.network(error.localizedDescription))
          }
          if let exactBytes, s.bytesWritten != exactBytes {
            return .failure(
              NotchHTTPDownloadError.sizeMismatch(expected: exactBytes, actual: s.bytesWritten)
            )
          }
          guard let response = s.response else {
            return .failure(NotchHTTPError.invalidResponse)
          }
          return .success(response)
        }
        finishIfPending(with: outcome)
      }

      private func failAndCancel(_ error: any Error, session: URLSession, task: URLSessionTask) {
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
        finishIfPending(with: .failure(error))
      }

      private static func writeAll(fd: Int32, buffer: UnsafeRawPointer, count: Int) -> Bool {
        var written = 0
        while written < count {
          let result = write(fd, buffer.advanced(by: written), count - written)
          if result < 0 {
            if errno == EINTR { continue }
            return false
          }
          if result == 0 { return false }
          written += result
        }
        return true
      }
    }
  }
#endif
