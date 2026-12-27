#if os(macOS)
  import Dispatch
  import Foundation
  import Network

  /// Temporary `Network.framework` HTTP/1.1 TCP server bound to a single LAN IPv4 address.
  ///
  /// Only created/started when a user drops a file. Never resolves URL paths against the
  /// filesystem: every valid request reads exclusively from the single pinned `LANShareFileHandle`
  /// in bounded 64 KiB chunks.
  @MainActor
  final class NetworkLANShareServer: LANShareServer {
    private struct ActiveConnection {
      let connection: NWConnection
      var buffer = Data()
      var readTimeoutWork: DispatchWorkItem?
      var writeTimeoutWork: DispatchWorkItem?
      var isSending = false
      var isClosed = false
    }

    private let allowLoopbackForTesting: Bool
    private var listener: NWListener?
    private var config: LANShareServerSessionConfig?
    private var boundPort: UInt16?
    private var onEvent: (@MainActor @Sendable (LANShareServerEvent) -> Void)?
    private var gate = LANShareConnectionGate()
    private var connections: [UUID: ActiveConnection] = [:]
    private var isStopped = false

    init(allowLoopbackForTesting: Bool = false) {
      self.allowLoopbackForTesting = allowLoopbackForTesting
    }

    func start(
      config: LANShareServerSessionConfig,
      onEvent: @escaping @MainActor @Sendable (LANShareServerEvent) -> Void
    ) throws {
      stop()

      let isAllowedBindAddress =
        LANShareAddressSelector.isUsableBindAddress(config.bindAddress)
        || (allowLoopbackForTesting && config.bindAddress == "127.0.0.1")
      guard isAllowedBindAddress,
        let ipv4 = IPv4Address(config.bindAddress)
      else {
        throw NetworkLANShareServerError.invalidBindAddress(config.bindAddress)
      }

      let parameters = NWParameters.tcp
      parameters.allowLocalEndpointReuse = false
      parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(ipv4), port: .any)

      let newListener = try NWListener(using: parameters)
      let sessionID = config.sessionID

      self.isStopped = false
      self.config = config
      self.boundPort = nil
      self.onEvent = onEvent
      self.gate = LANShareConnectionGate(maxConcurrent: config.maxConcurrentConnections)
      self.listener = newListener

      newListener.stateUpdateHandler = Self.makeListenerStateHandler(
        sessionID: sessionID
      ) { [weak self] state in
        self?.handleListenerState(state, sessionID: sessionID)
      }

      newListener.newConnectionHandler = Self.makeNewConnectionHandler(
        sessionID: sessionID
      ) { [weak self] connection in
        self?.handleNewConnection(connection, sessionID: sessionID)
      }

      newListener.start(queue: .main)
    }

    func stop() {
      isStopped = true
      let currentListener = listener
      listener = nil
      currentListener?.stateUpdateHandler = nil
      currentListener?.newConnectionHandler = nil
      currentListener?.cancel()

      let activeIDs = Array(connections.keys)
      for id in activeIDs {
        closeConnection(id: id)
      }
      gate.drainAll()
      config = nil
      boundPort = nil
      onEvent = nil
    }

    // MARK: - Listener Handling

    private func handleListenerState(_ state: NWListener.State, sessionID: UUID) {
      guard !isStopped, config?.sessionID == sessionID else { return }

      switch state {
      case .ready:
        guard let port = listener?.port?.rawValue, port > 0 else {
          let callback = onEvent
          stop()
          callback?(.listenerFailed(sessionID: sessionID, reason: "Failed to bind ephemeral port."))
          return
        }
        boundPort = port
        onEvent?(.ready(sessionID: sessionID, port: port))

      case .failed(let error):
        let callback = onEvent
        stop()
        callback?(.listenerFailed(sessionID: sessionID, reason: error.localizedDescription))

      case .waiting(let error):
        // The listener cannot start (Local Network permission denied or pending, firewall, no
        // network). Fail visibly instead of showing "Starting…" until the share times out.
        let callback = onEvent
        stop()
        callback?(
          .listenerFailed(
            sessionID: sessionID,
            reason:
              "Cannot listen on the local network (\(error.localizedDescription)). Check Local Network access in System Settings."
          ))

      case .cancelled:
        break

      default:
        break
      }
    }

    private func handleNewConnection(_ connection: NWConnection, sessionID: UUID) {
      guard !isStopped, let config, config.sessionID == sessionID else {
        connection.cancel()
        return
      }

      let connectionID = UUID()
      guard gate.tryAcquire(connectionID) else {
        connection.cancel()
        return
      }

      var entry = ActiveConnection(connection: connection)
      let timeoutWork = Self.makeTimeoutWork(
        after: config.requestReadTimeout
      ) { [weak self] in
        self?.handleConnectionTimeout(connectionID: connectionID, sessionID: sessionID)
      }
      entry.readTimeoutWork = timeoutWork
      connections[connectionID] = entry

      connection.stateUpdateHandler = Self.makeConnectionStateHandler { [weak self] state in
        self?.handleConnectionState(state, connectionID: connectionID, sessionID: sessionID)
      }

      connection.start(queue: .main)
      DispatchQueue.main.asyncAfter(
        deadline: .now() + Self.dispatchTimeInterval(from: config.requestReadTimeout),
        execute: timeoutWork
      )
      receiveNextHeaderChunk(connectionID: connectionID, sessionID: sessionID)
    }

    // MARK: - Connection Lifecycle

    private func handleConnectionState(
      _ state: NWConnection.State,
      connectionID: UUID,
      sessionID: UUID
    ) {
      guard !isStopped, config?.sessionID == sessionID else { return }
      switch state {
      case .failed, .cancelled:
        closeConnection(id: connectionID)
      default:
        break
      }
    }

    private func handleConnectionTimeout(connectionID: UUID, sessionID: UUID) {
      guard !isStopped, config?.sessionID == sessionID else { return }
      closeConnection(id: connectionID)
    }

    private func closeConnection(id: UUID) {
      guard var entry = connections.removeValue(forKey: id), !entry.isClosed else { return }
      entry.isClosed = true
      entry.readTimeoutWork?.cancel()
      entry.readTimeoutWork = nil
      entry.writeTimeoutWork?.cancel()
      entry.writeTimeoutWork = nil
      entry.connection.stateUpdateHandler = nil
      entry.connection.cancel()
      gate.release(id)
    }

    private func cancelReadTimeout(for connectionID: UUID) {
      connections[connectionID]?.readTimeoutWork?.cancel()
      connections[connectionID]?.readTimeoutWork = nil
    }

    private func resetWriteTimeout(connectionID: UUID, sessionID: UUID) {
      guard !isStopped, let config, config.sessionID == sessionID,
        var entry = connections[connectionID], !entry.isClosed
      else {
        return
      }
      entry.writeTimeoutWork?.cancel()
      let work = Self.makeTimeoutWork(after: config.writeStallTimeout) { [weak self] in
        self?.handleConnectionTimeout(connectionID: connectionID, sessionID: sessionID)
      }
      entry.writeTimeoutWork = work
      connections[connectionID] = entry
      DispatchQueue.main.asyncAfter(
        deadline: .now() + Self.dispatchTimeInterval(from: config.writeStallTimeout),
        execute: work
      )
    }

    // MARK: - Request Reading & Parsing

    private func receiveNextHeaderChunk(connectionID: UUID, sessionID: UUID) {
      guard !isStopped, let config, config.sessionID == sessionID,
        let entry = connections[connectionID], !entry.isClosed
      else {
        return
      }

      let remaining = config.maxHeaderBytes - entry.buffer.count
      guard remaining > 0 else {
        sendTerminalResponse(
          LANShareHTTPResponse.headersTooLarge(),
          connectionID: connectionID,
          sessionID: sessionID,
          countsAsCompletedDownload: false
        )
        return
      }

      entry.connection.receive(
        minimumIncompleteLength: 1,
        maximumLength: remaining,
        completion: Self.makeReceiveHandler { [weak self] data, _, isComplete, error in
          self?.handleReceivedHeaderData(
            data,
            isComplete: isComplete,
            error: error,
            connectionID: connectionID,
            sessionID: sessionID
          )
        }
      )
    }

    private func handleReceivedHeaderData(
      _ data: Data?,
      isComplete: Bool,
      error: NWError?,
      connectionID: UUID,
      sessionID: UUID
    ) {
      guard !isStopped, let config, config.sessionID == sessionID,
        var entry = connections[connectionID], !entry.isClosed
      else {
        return
      }

      if error != nil {
        closeConnection(id: connectionID)
        return
      }

      if let data, !data.isEmpty {
        entry.buffer.append(data)
        connections[connectionID] = entry
      }

      let parseResult = LANShareHTTPParser.parse(
        entry.buffer,
        maxHeaderBytes: config.maxHeaderBytes
      )

      switch parseResult {
      case .incomplete:
        if isComplete {
          closeConnection(id: connectionID)
        } else {
          receiveNextHeaderChunk(connectionID: connectionID, sessionID: sessionID)
        }

      case .headersTooLarge:
        cancelReadTimeout(for: connectionID)
        sendTerminalResponse(
          LANShareHTTPResponse.headersTooLarge(),
          connectionID: connectionID,
          sessionID: sessionID,
          countsAsCompletedDownload: false
        )

      case .badRequest:
        cancelReadTimeout(for: connectionID)
        sendTerminalResponse(
          LANShareHTTPResponse.badRequest(),
          connectionID: connectionID,
          sessionID: sessionID,
          countsAsCompletedDownload: false
        )

      case .request(let request):
        cancelReadTimeout(for: connectionID)
        let decision = LANShareRouter.route(
          request: request,
          expectedToken: config.token,
          expectedHost: config.bindAddress,
          expectedPort: boundPort
        )
        handleRouteDecision(
          decision,
          requestMethod: request.method,
          connectionID: connectionID,
          sessionID: sessionID
        )
      }
    }

    // MARK: - Response Sending & Bounded Streaming

    private func handleRouteDecision(
      _ decision: LANShareRouteDecision,
      requestMethod: String,
      connectionID: UUID,
      sessionID: UUID
    ) {
      guard !isStopped, let config, config.sessionID == sessionID else { return }
      let includeBody = requestMethod != "HEAD"

      switch decision {
      case .notFound:
        sendTerminalResponse(
          LANShareHTTPResponse.notFound(includeBody: includeBody),
          connectionID: connectionID,
          sessionID: sessionID,
          countsAsCompletedDownload: false
        )

      case .methodNotAllowed:
        sendTerminalResponse(
          LANShareHTTPResponse.methodNotAllowed(includeBody: includeBody),
          connectionID: connectionID,
          sessionID: sessionID,
          countsAsCompletedDownload: false
        )

      case .serveFile(let isHead):
        let headers = LANShareHTTPResponse.fileHeaders(
          filename: config.filename,
          byteCount: config.byteCount
        )
        if isHead || config.byteCount == 0 {
          sendTerminalResponse(
            headers,
            connectionID: connectionID,
            sessionID: sessionID,
            countsAsCompletedDownload: !isHead
          )
        } else {
          sendFileHeadersThenStream(
            headers,
            connectionID: connectionID,
            sessionID: sessionID
          )
        }
      }
    }

    private func sendTerminalResponse(
      _ data: Data,
      connectionID: UUID,
      sessionID: UUID,
      countsAsCompletedDownload: Bool
    ) {
      guard !isStopped, config?.sessionID == sessionID,
        var entry = connections[connectionID], !entry.isClosed
      else {
        return
      }

      entry.isSending = true
      connections[connectionID] = entry
      resetWriteTimeout(connectionID: connectionID, sessionID: sessionID)

      entry.connection.send(
        content: data,
        contentContext: .finalMessage,
        isComplete: true,
        completion: .contentProcessed(
          Self.makeSendHandler { [weak self] error in
            self?.handleTerminalSendComplete(
              error: error,
              connectionID: connectionID,
              sessionID: sessionID,
              countsAsCompletedDownload: countsAsCompletedDownload
            )
          }
        )
      )
    }

    private func handleTerminalSendComplete(
      error: NWError?,
      connectionID: UUID,
      sessionID: UUID,
      countsAsCompletedDownload: Bool
    ) {
      guard !isStopped, config?.sessionID == sessionID, connections[connectionID] != nil else {
        return
      }
      let callback = error == nil && countsAsCompletedDownload ? onEvent : nil
      closeConnection(id: connectionID)
      callback?(.downloadCompleted(sessionID: sessionID))
    }

    private func sendFileHeadersThenStream(
      _ headers: Data,
      connectionID: UUID,
      sessionID: UUID
    ) {
      guard !isStopped, config?.sessionID == sessionID,
        var entry = connections[connectionID], !entry.isClosed
      else {
        return
      }

      entry.isSending = true
      connections[connectionID] = entry
      resetWriteTimeout(connectionID: connectionID, sessionID: sessionID)

      entry.connection.send(
        content: headers,
        contentContext: .defaultMessage,
        isComplete: true,
        completion: .contentProcessed(
          Self.makeSendHandler { [weak self] error in
            self?.handleHeaderSendComplete(
              error: error,
              connectionID: connectionID,
              sessionID: sessionID
            )
          }
        )
      )
    }

    private func handleHeaderSendComplete(
      error: NWError?,
      connectionID: UUID,
      sessionID: UUID
    ) {
      guard !isStopped, config?.sessionID == sessionID, connections[connectionID] != nil else {
        return
      }
      guard error == nil else {
        closeConnection(id: connectionID)
        return
      }
      streamNextChunk(offset: 0, connectionID: connectionID, sessionID: sessionID)
    }

    private func streamNextChunk(offset: Int64, connectionID: UUID, sessionID: UUID) {
      guard !isStopped, let config, config.sessionID == sessionID,
        connections[connectionID] != nil
      else {
        return
      }

      let fileHandle = config.fileHandle
      let chunkSize = config.chunkSizeBytes
      let totalBytes = config.byteCount

      Task { @MainActor [weak self] in
        let result = await Self.readChunkOffMain(
          handle: fileHandle,
          offset: offset,
          maxBytes: chunkSize
        )
        guard let self, !self.isStopped, self.config?.sessionID == sessionID,
          let entry = self.connections[connectionID], !entry.isClosed
        else {
          return
        }

        switch result {
        case .failure:
          self.closeConnection(id: connectionID)

        case .success(let chunk):
          guard !chunk.isEmpty else {
            self.closeConnection(id: connectionID)
            return
          }
          let nextOffset = offset + Int64(chunk.count)
          let isFinal = nextOffset >= totalBytes
          self.resetWriteTimeout(connectionID: connectionID, sessionID: sessionID)

          entry.connection.send(
            content: chunk,
            contentContext: isFinal ? .finalMessage : .defaultMessage,
            isComplete: true,
            completion: .contentProcessed(
              Self.makeSendHandler { [weak self] error in
                self?.handleChunkSendComplete(
                  error: error,
                  nextOffset: nextOffset,
                  totalBytes: totalBytes,
                  isFinal: isFinal,
                  connectionID: connectionID,
                  sessionID: sessionID
                )
              }
            )
          )
        }
      }
    }

    private func handleChunkSendComplete(
      error: NWError?,
      nextOffset: Int64,
      totalBytes: Int64,
      isFinal: Bool,
      connectionID: UUID,
      sessionID: UUID
    ) {
      guard !isStopped, config?.sessionID == sessionID, connections[connectionID] != nil else {
        return
      }
      guard error == nil else {
        closeConnection(id: connectionID)
        return
      }
      if isFinal {
        let completed = nextOffset == totalBytes
        let callback = completed ? onEvent : nil
        closeConnection(id: connectionID)
        callback?(.downloadCompleted(sessionID: sessionID))
      } else {
        streamNextChunk(offset: nextOffset, connectionID: connectionID, sessionID: sessionID)
      }
    }

    // MARK: - Nonisolated Trampolines

    private nonisolated static func readChunkOffMain(
      handle: LANShareFileHandle,
      offset: Int64,
      maxBytes: Int
    ) async -> Result<Data, LANShareFileError> {
      await withCheckedContinuation { continuation in
        DispatchQueue.global(qos: .utility).async {
          do {
            let data = try handle.readChunk(at: offset, maxBytes: maxBytes)
            continuation.resume(returning: .success(data))
          } catch let error as LANShareFileError {
            continuation.resume(returning: .failure(error))
          } catch {
            continuation.resume(returning: .failure(.readFailed(EIO)))
          }
        }
      }
    }

    private nonisolated static func makeListenerStateHandler(
      sessionID _: UUID,
      handler: @escaping @MainActor @Sendable (NWListener.State) -> Void
    ) -> @Sendable (NWListener.State) -> Void {
      { state in
        Task { @MainActor in
          handler(state)
        }
      }
    }

    private nonisolated static func makeNewConnectionHandler(
      sessionID _: UUID,
      handler: @escaping @MainActor @Sendable (NWConnection) -> Void
    ) -> @Sendable (NWConnection) -> Void {
      { connection in
        Task { @MainActor in
          handler(connection)
        }
      }
    }

    private nonisolated static func makeConnectionStateHandler(
      handler: @escaping @MainActor @Sendable (NWConnection.State) -> Void
    ) -> @Sendable (NWConnection.State) -> Void {
      { state in
        Task { @MainActor in
          handler(state)
        }
      }
    }

    private nonisolated static func makeReceiveHandler(
      handler:
        @escaping @MainActor @Sendable (Data?, NWConnection.ContentContext?, Bool, NWError?)
        -> Void
    ) -> @Sendable (Data?, NWConnection.ContentContext?, Bool, NWError?) -> Void {
      { data, context, isComplete, error in
        Task { @MainActor in
          handler(data, context, isComplete, error)
        }
      }
    }

    private nonisolated static func makeSendHandler(
      handler: @escaping @MainActor @Sendable (NWError?) -> Void
    ) -> @Sendable (NWError?) -> Void {
      { error in
        Task { @MainActor in
          handler(error)
        }
      }
    }

    private nonisolated static func makeTimeoutWork(
      after _: Duration,
      action: @escaping @MainActor @Sendable () -> Void
    ) -> DispatchWorkItem {
      DispatchWorkItem {
        Task { @MainActor in
          action()
        }
      }
    }

    private nonisolated static func dispatchTimeInterval(
      from duration: Duration
    ) -> DispatchTimeInterval {
      let components = duration.components
      let millis = components.seconds * 1000 + components.attoseconds / 1_000_000_000_000_000
      return .milliseconds(Int(max(1, min(millis, Int64(Int.max)))))
    }
  }

  enum NetworkLANShareServerError: Error, Equatable, Sendable {
    case invalidBindAddress(String)
  }
#endif
