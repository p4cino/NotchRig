#if os(macOS)
  import Dispatch
  import Foundation
  import Network

  /// Opens a `Network.framework` listener on `127.0.0.1` for one sign-in attempt.
  ///
  /// `unavailable` is the error that the plugin shows when no socket can be opened or it fails,
  /// so each plugin keeps its own error type.
  public struct NetworkOAuthLoopbackListener: OAuthLoopbackListening {
    private let unavailable: any Error & Sendable

    public init(unavailable: any Error & Sendable) {
      self.unavailable = unavailable
    }

    public func open() async throws -> any OAuthLoopbackSession {
      let session = try NetworkOAuthLoopbackSession(unavailable: unavailable)
      do {
        try await session.start()
      } catch {
        session.close()
        throw error
      }
      return session
    }
  }

  /// A loopback HTTP listener that lives for exactly one sign-in.
  ///
  /// - It binds `127.0.0.1` only, on a port the system chooses.
  /// - It answers a `GET /callback` whose `Host` is its own address and `state` is the attempt's.
  ///   Anything else gets an error page and changes nothing, so a stray request cannot end the
  ///   sign-in or answer it.
  /// - After the first accepted request it stops listening at once. Closing, cancelling and
  ///   deallocating all leave no socket behind.
  @MainActor
  public final class NetworkOAuthLoopbackSession: OAuthLoopbackSession {
    private struct Connection {
      let connection: NWConnection
      var buffer = Data()
      var timeout: DispatchWorkItem?
      /// The answer is on its way; the connection closes when it was sent.
      var isResponding = false
      let sequence: Int
    }

    private static let readTimeout: TimeInterval = 5
    private static let maximumConnections = 4

    private let listener: NWListener
    private let unavailable: any Error & Sendable
    private var port: UInt16 = 0
    private var readyContinuation: CheckedContinuation<Void, any Error>?
    private var waiter: CheckedContinuation<URL, any Error>?
    private var accepts: (@Sendable (URL) -> Bool)?
    private var isClosed = false
    private var connections: [UUID: Connection] = [:]
    private var connectionCounter = 0

    public var redirectURI: String { OAuthLoopbackRequest.redirectURI(port: port) }

    init(unavailable: any Error & Sendable) throws {
      self.unavailable = unavailable
      let parameters = NWParameters.tcp
      parameters.allowLocalEndpointReuse = false
      parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
      do {
        listener = try NWListener(using: parameters)
      } catch {
        throw unavailable
      }
    }

    /// Returns once the listener is bound and its port is known.
    func start() async throws {
      listener.stateUpdateHandler = Self.makeStateHandler { [weak self] state in
        self?.handle(state)
      }
      listener.newConnectionHandler = Self.makeConnectionHandler { [weak self] connection in
        self?.accept(connection)
      }
      try await withTaskCancellationHandler {
        try await waitUntilReady()
      } onCancel: {
        Task { @MainActor [weak self] in self?.close() }
      }
    }

    private func waitUntilReady() async throws {
      try await withCheckedThrowingContinuation {
        (continuation: CheckedContinuation<Void, any Error>) in
        if isClosed {
          continuation.resume(throwing: CancellationError())
          return
        }
        readyContinuation = continuation
        listener.start(queue: .main)
      }
    }

    public func callback(accepting accepts: @escaping @Sendable (URL) -> Bool) async throws -> URL {
      try await withTaskCancellationHandler {
        try await waitForRequest(accepting: accepts)
      } onCancel: {
        Task { @MainActor [weak self] in self?.close() }
      }
    }

    private func waitForRequest(accepting accepts: @escaping @Sendable (URL) -> Bool)
      async throws -> URL
    {
      try await withCheckedThrowingContinuation {
        (continuation: CheckedContinuation<URL, any Error>) in
        if isClosed || waiter != nil {
          continuation.resume(throwing: CancellationError())
          return
        }
        self.accepts = accepts
        waiter = continuation
      }
    }

    public func close() {
      finish(.failure(CancellationError()))
    }

    // MARK: Listener

    private func handle(_ state: NWListener.State) {
      switch state {
      case .ready:
        guard let bound = listener.port?.rawValue, bound > 0 else {
          finish(.failure(unavailable))
          return
        }
        port = bound
        readyContinuation?.resume()
        readyContinuation = nil
      case .failed:
        finish(.failure(unavailable))
      case .waiting:
        // Not ready yet and not able to be: fail now. After the port is known, a passing wait
        // changes nothing for a socket on the loopback address.
        if readyContinuation != nil { finish(.failure(unavailable)) }
      default:
        break
      }
    }

    /// Stops listening, drops the connections that have no answer pending and reports `result`
    /// to whoever waits. Only the first call has an effect on the waiter.
    private func finish(_ result: Result<URL, any Error>) {
      isClosed = true
      listener.stateUpdateHandler = nil
      listener.newConnectionHandler = nil
      listener.cancel()
      for id in Array(connections.keys) where connections[id]?.isResponding == false {
        drop(id)
      }
      accepts = nil
      if let readyContinuation {
        self.readyContinuation = nil
        if case .failure(let error) = result {
          readyContinuation.resume(throwing: error)
        } else {
          readyContinuation.resume()
        }
      }
      if let waiter {
        self.waiter = nil
        waiter.resume(with: result)
      }
    }

    // MARK: Connections

    private func accept(_ connection: NWConnection) {
      guard !isClosed else {
        connection.cancel()
        return
      }
      if connections.count >= Self.maximumConnections {
        // Make room by dropping the longest-waiting idle connection, so that a process that holds
        // sockets open cannot keep the browser's request out.
        guard
          let oldest = connections.filter({ !$0.value.isResponding })
            .min(by: { $0.value.sequence < $1.value.sequence })?.key
        else {
          connection.cancel()
          return
        }
        drop(oldest)
      }
      let id = UUID()
      connectionCounter += 1
      var entry = Connection(connection: connection, sequence: connectionCounter)
      let timeout = Self.makeTimeout { [weak self] in self?.drop(id) }
      entry.timeout = timeout
      connections[id] = entry
      connection.stateUpdateHandler = Self.makeConnectionStateHandler { [weak self] state in
        switch state {
        case .failed, .cancelled: self?.drop(id)
        default: break
        }
      }
      connection.start(queue: .main)
      DispatchQueue.main.asyncAfter(deadline: .now() + Self.readTimeout, execute: timeout)
      receive(id)
    }

    private func receive(_ id: UUID) {
      guard let entry = connections[id] else { return }
      let remaining = OAuthLoopbackRequest.maximumHeadBytes - entry.buffer.count
      guard remaining > 0 else {
        respond(to: id, status: 431)
        return
      }
      entry.connection.receive(
        minimumIncompleteLength: 1, maximumLength: remaining,
        completion: Self.makeReceiveHandler { [weak self] data, isComplete, error in
          self?.received(data, isComplete: isComplete, error: error, from: id)
        })
    }

    private func received(_ data: Data?, isComplete: Bool, error: NWError?, from id: UUID) {
      guard var entry = connections[id], !entry.isResponding else { return }
      if error != nil {
        drop(id)
        return
      }
      if let data { entry.buffer.append(data) }
      connections[id] = entry

      switch OAuthLoopbackRequest.read(entry.buffer, port: port) {
      case .incomplete:
        if isComplete { drop(id) } else { receive(id) }
      case .rejected(let status):
        respond(to: id, status: status)
      case .callback(let url):
        guard !isClosed, let accepts, accepts(url) else {
          respond(to: id, status: 400)
          return
        }
        respond(to: id, status: 200)
        finish(.success(url))
      }
    }

    private func respond(to id: UUID, status: Int) {
      guard var entry = connections[id] else { return }
      entry.isResponding = true
      connections[id] = entry
      // `isComplete: true` on the only send: see the Network.framework note in docs/prompts.
      entry.connection.send(
        content: OAuthLoopbackRequest.response(status: status),
        contentContext: .finalMessage, isComplete: true,
        completion: .contentProcessed(Self.makeSendHandler { [weak self] in self?.drop(id) }))
    }

    private func drop(_ id: UUID) {
      guard let entry = connections.removeValue(forKey: id) else { return }
      entry.timeout?.cancel()
      entry.connection.stateUpdateHandler = nil
      entry.connection.cancel()
    }

    // MARK: Handlers
    // Built outside the main actor: Network.framework calls them on its own queue.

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

    private nonisolated static func makeReceiveHandler(
      _ handler: @escaping @MainActor @Sendable (Data?, Bool, NWError?) -> Void
    ) -> @Sendable (Data?, NWConnection.ContentContext?, Bool, NWError?) -> Void {
      { data, _, isComplete, error in
        Task { @MainActor in handler(data, isComplete, error) }
      }
    }

    private nonisolated static func makeSendHandler(
      _ handler: @escaping @MainActor @Sendable () -> Void
    ) -> @Sendable (NWError?) -> Void {
      { _ in Task { @MainActor in handler() } }
    }

    private nonisolated static func makeTimeout(
      _ action: @escaping @MainActor @Sendable () -> Void
    ) -> DispatchWorkItem {
      DispatchWorkItem { Task { @MainActor in action() } }
    }
  }
#endif
