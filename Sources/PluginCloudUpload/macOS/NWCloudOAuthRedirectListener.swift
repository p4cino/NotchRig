#if os(macOS)
  import Dispatch
  import Foundation
  import Network

  /// Loopback-only redirect listener (RFC 8252 §7.3) on `Network.framework`.
  ///
  /// Binds `127.0.0.1` on an ephemeral port, only while a sign-in is running. It reads at most 8 KiB
  /// per request, answers every request with a fixed page, and after the first request that carries
  /// the expected `state` it stops listening for good. Wrong or malformed requests get an error page
  /// and the listener keeps waiting until the flow's two-minute timeout closes it.
  @MainActor
  final class NWCloudOAuthRedirectListener: CloudOAuthRedirectListening {
    func open(expectedState: String) async throws -> any CloudOAuthRedirectSession {
      let parameters = NWParameters.tcp
      parameters.allowLocalEndpointReuse = false
      parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
      let session = NWCloudOAuthRedirectSession(
        listener: try NWListener(using: parameters), expectedState: expectedState)
      try await session.start()
      return session
    }
  }

  @MainActor
  final class NWCloudOAuthRedirectSession: CloudOAuthRedirectSession {
    private struct Connection {
      let connection: NWConnection
      var buffer = Data()
      var timeout: DispatchWorkItem?
    }

    static let maximumConnections = 8
    static let readTimeout: TimeInterval = 5

    private let listener: NWListener
    private let expectedState: String
    private var connections: [UUID: Connection] = [:]
    private var readyContinuation: CheckedContinuation<UInt16, any Error>?
    private var callbackContinuation: CheckedContinuation<CloudOAuthCallback, any Error>?
    private var result: Result<CloudOAuthCallback, any Error>?
    private var isClosed = false
    private var isCompleted = false
    private var failure: (any Error)?
    private(set) var port: UInt16 = 0

    init(listener: NWListener, expectedState: String) {
      self.listener = listener
      self.expectedState = expectedState
    }

    func start() async throws {
      listener.stateUpdateHandler = Self.makeStateHandler { [weak self] state in
        self?.handleListenerState(state)
      }
      listener.newConnectionHandler = Self.makeConnectionHandler { [weak self] connection in
        self?.handleNewConnection(connection)
      }
      port = try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
          guard !isClosed else {
            continuation.resume(throwing: CancellationError())
            return
          }
          readyContinuation = continuation
          listener.start(queue: .main)
        }
      } onCancel: {
        Task { @MainActor [weak self] in self?.close() }
      }
    }

    func awaitCallback() async throws -> CloudOAuthCallback {
      try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
          if let result {
            continuation.resume(with: result)
          } else if isClosed {
            continuation.resume(throwing: CancellationError())
          } else {
            callbackContinuation = continuation
          }
        }
      } onCancel: {
        Task { @MainActor [weak self] in self?.close() }
      }
    }

    func close() {
      guard !isClosed else { return }
      isClosed = true
      listener.stateUpdateHandler = nil
      listener.newConnectionHandler = nil
      listener.cancel()
      // After the accepted request the answer page may still be in flight; that connection cancels
      // itself once it is sent (or after the safety timeout) and nothing new is accepted.
      if !isCompleted {
        for connection in connections.values {
          connection.timeout?.cancel()
          connection.connection.cancel()
        }
        connections.removeAll()
      }
      readyContinuation?.resume(throwing: CancellationError())
      readyContinuation = nil
      if result == nil {
        callbackContinuation?.resume(throwing: failure ?? CancellationError())
      }
      callbackContinuation = nil
    }

    // MARK: Listener

    private func handleListenerState(_ state: NWListener.State) {
      guard !isClosed else { return }
      switch state {
      case .ready:
        guard let port = listener.port?.rawValue, port > 0 else {
          failStart()
          return
        }
        readyContinuation?.resume(returning: port)
        readyContinuation = nil
      case .failed, .waiting:
        failStart()
      default:
        break
      }
    }

    private func failStart() {
      let continuation = readyContinuation
      readyContinuation = nil
      // A failure after the listener was ready ends the wait with an error, not a cancellation.
      failure = CloudUploadError.oauthListenerFailed
      close()
      continuation?.resume(throwing: CloudUploadError.oauthListenerFailed)
    }

    private func handleNewConnection(_ connection: NWConnection) {
      guard !isClosed, !isCompleted, connections.count < Self.maximumConnections else {
        connection.cancel()
        return
      }
      let id = UUID()
      let timeout = DispatchWorkItem { [weak self] in
        MainActor.assumeIsolated { self?.drop(id) }
      }
      connections[id] = Connection(connection: connection, timeout: timeout)
      DispatchQueue.main.asyncAfter(deadline: .now() + Self.readTimeout, execute: timeout)
      connection.stateUpdateHandler = Self.makeConnectionStateHandler { [weak self] state in
        if case .failed = state { self?.drop(id) }
        if case .cancelled = state { self?.drop(id) }
      }
      connection.start(queue: .main)
      receive(id)
    }

    private func receive(_ id: UUID) {
      guard let connection = connections[id]?.connection else { return }
      connection.receive(
        minimumIncompleteLength: 1,
        maximumLength: CloudOAuthCallbackEvaluator.maximumRequestHeadBytes
      ) { [weak self] data, _, isComplete, error in
        Task { @MainActor in
          self?.didReceive(id, data: data, isComplete: isComplete, failed: error != nil)
        }
      }
    }

    private func didReceive(_ id: UUID, data: Data?, isComplete: Bool, failed: Bool) {
      guard !isClosed, var entry = connections[id] else { return }
      if let data { entry.buffer.append(data) }
      connections[id] = entry

      let terminator = Data("\r\n\r\n".utf8)
      if let range = entry.buffer.range(of: terminator) {
        respond(id, head: entry.buffer[..<range.lowerBound])
      } else if entry.buffer.count >= CloudOAuthCallbackEvaluator.maximumRequestHeadBytes {
        respond(id, head: entry.buffer)
      } else if failed || isComplete {
        drop(id)
      } else {
        receive(id)
      }
    }

    private func respond(_ id: UUID, head: Data) {
      guard let entry = connections[id] else { return }
      entry.timeout?.cancel()
      let connection = entry.connection
      let outcome: CloudOAuthCallbackEvaluator.Outcome =
        isCompleted
        ? .rejected(status: 400)
        : CloudOAuthCallbackEvaluator.evaluate(head: head, expectedState: expectedState, port: port)
      connection.send(
        content: CloudOAuthCallbackEvaluator.responseData(for: outcome),
        contentContext: .finalMessage,
        isComplete: true,
        completion: .contentProcessed { _ in connection.cancel() }
      )
      if case .accepted(let callback) = outcome {
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.readTimeout) { [weak self] in
          MainActor.assumeIsolated { self?.drop(id) }
        }
        complete(with: callback)
      }
    }

    /// The one accepted request: stop listening, hand the callback over.
    private func complete(with callback: CloudOAuthCallback) {
      isCompleted = true
      listener.stateUpdateHandler = nil
      listener.newConnectionHandler = nil
      listener.cancel()
      if let continuation = callbackContinuation {
        callbackContinuation = nil
        continuation.resume(returning: callback)
      } else {
        result = .success(callback)
      }
    }

    private func drop(_ id: UUID) {
      guard let entry = connections.removeValue(forKey: id) else { return }
      entry.timeout?.cancel()
      entry.connection.cancel()
    }

    // MARK: Handlers (built off the main actor; they only hop back)

    private nonisolated static func makeStateHandler(
      _ handler: @escaping @MainActor @Sendable (NWListener.State) -> Void
    ) -> @Sendable (NWListener.State) -> Void {
      { state in Task { @MainActor in handler(state) } }
    }

    private nonisolated static func makeConnectionHandler(
      _ handler: @escaping @MainActor @Sendable (NWConnection) -> Void
    ) -> @Sendable (NWConnection) -> Void {
      { connection in Task { @MainActor in handler(connection) } }
    }

    private nonisolated static func makeConnectionStateHandler(
      _ handler: @escaping @MainActor @Sendable (NWConnection.State) -> Void
    ) -> @Sendable (NWConnection.State) -> Void {
      { state in Task { @MainActor in handler(state) } }
    }
  }
#endif
