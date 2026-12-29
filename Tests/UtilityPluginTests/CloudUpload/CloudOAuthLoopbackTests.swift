#if os(macOS)
  import Dispatch
  import Foundation
  import Network
  import OAuthLoopback
  import Synchronization
  import Testing

  @testable import PluginCloudUpload

  /// Sends raw bytes to 127.0.0.1 and returns what comes back (nil when the connection failed).
  /// Loopback only: no external network is involved.
  private final class CloudOAuthLoopbackClient: Sendable {
    private struct State {
      var received = Data()
      var finished = false
      var continuation: CheckedContinuation<String?, Never>?
    }

    private let connection: NWConnection
    private let state = Mutex(State())

    init(port: UInt16) {
      connection = NWConnection(
        host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port) ?? 1, using: .tcp)
    }

    func exchange(_ request: String) async -> String? {
      await withCheckedContinuation { continuation in
        state.withLock { $0.continuation = continuation }
        connection.stateUpdateHandler = { [self] newState in
          switch newState {
          case .ready:
            connection.send(
              content: Data(request.utf8), contentContext: .defaultMessage, isComplete: true,
              completion: .contentProcessed { _ in })
            receive()
          case .failed, .cancelled, .waiting:
            finish()
          default:
            break
          }
        }
        connection.start(queue: .global())
        DispatchQueue.global().asyncAfter(deadline: .now() + 5) { [self] in finish() }
      }
    }

    private func receive() {
      connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) {
        [self] data, _, isComplete, error in
        if let data { state.withLock { $0.received.append(data) } }
        if isComplete || error != nil {
          finish()
        } else {
          receive()
        }
      }
    }

    private func finish() {
      let result = state.withLock { s -> (CheckedContinuation<String?, Never>, String?)? in
        guard !s.finished, let continuation = s.continuation else { return nil }
        s.finished = true
        s.continuation = nil
        return (
          continuation, s.received.isEmpty ? nil : String(decoding: s.received, as: UTF8.self)
        )
      }
      connection.cancel()
      if let (continuation, text) = result { continuation.resume(returning: text) }
    }
  }

  @Suite("PluginCloudUpload OAuth: real loopback listener")
  @MainActor
  struct CloudOAuthLoopbackTests {
    private func request(port: UInt16, target: String) -> String {
      "GET \(target) HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nConnection: close\r\n\r\n"
    }

    private func open() async throws -> (any OAuthLoopbackSession, UInt16) {
      let session = try await NetworkOAuthLoopbackListener(
        unavailable: CloudUploadError.oauthListenerFailed
      ).open()
      let port = try #require(
        URL(string: session.redirectURI).flatMap(\.port).flatMap { UInt16(exactly: $0) })
      return (session, port)
    }

    private func wait(
      _ session: any OAuthLoopbackSession, state: String
    ) -> Task<URL, any Error> {
      Task { @MainActor in
        try await session.callback(accepting: {
          CloudOAuthCallbackParser.hasMatchingState($0, expectedState: state)
        })
      }
    }

    @Test("Only the request with the expected state is accepted, once, then the port closes")
    func acceptsOneMatchingRequest() async throws {
      let (session, port) = try await open()
      defer { session.close() }
      #expect(port > 0)
      let waiter = wait(session, state: "STATE-1")

      let wrong = await CloudOAuthLoopbackClient(port: port)
        .exchange(request(port: port, target: "/callback?code=EVIL&state=WRONG"))
      #expect(wrong?.hasPrefix("HTTP/1.1 400") == true)
      let other = await CloudOAuthLoopbackClient(port: port)
        .exchange(request(port: port, target: "/other"))
      #expect(other?.hasPrefix("HTTP/1.1 404") == true)
      let foreignHost = await CloudOAuthLoopbackClient(port: port)
        .exchange(
          "GET /callback?code=EVIL&state=STATE-1 HTTP/1.1\r\nHost: evil.example\r\n\r\n")
      #expect(foreignHost?.hasPrefix("HTTP/1.1 400") == true)

      let good = await CloudOAuthLoopbackClient(port: port)
        .exchange(request(port: port, target: "/callback?code=GOOD-CODE&state=STATE-1"))
      #expect(good?.hasPrefix("HTTP/1.1 200") == true)
      #expect(good?.contains("GOOD-CODE") == false)
      let accepted = try await waiter.value
      #expect(try CloudOAuthCallbackParser.callback(from: accepted) == .code("GOOD-CODE"))

      let late = await CloudOAuthLoopbackClient(port: port)
        .exchange(request(port: port, target: "/callback?code=SECOND&state=STATE-1"))
      #expect(late?.hasPrefix("HTTP/1.1 200") != true)
    }

    @Test("close() ends a pending wait and frees the port")
    func closeEndsWait() async throws {
      let (session, port) = try await open()
      let waiter = wait(session, state: "S")
      await Task.yield()
      session.close()
      await #expect(throws: CancellationError.self) { _ = try await waiter.value }
      let afterClose = await CloudOAuthLoopbackClient(port: port)
        .exchange(request(port: port, target: "/callback?code=X&state=S"))
      #expect(afterClose?.hasPrefix("HTTP/1.1 200") != true)
    }
  }
#endif
