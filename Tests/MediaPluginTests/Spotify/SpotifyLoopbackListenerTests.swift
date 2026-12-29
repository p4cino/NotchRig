#if os(macOS)
  import Darwin
  import Foundation
  import Testing

  @testable import PluginSpotify

  /// The real `Network.framework` listener, with a plain TCP client on the loopback address. No
  /// traffic leaves the Mac and no permission is involved.
  @MainActor
  struct SpotifyLoopbackListenerTests {
    private let state = "expected-state"

    private func open() async throws -> (NetworkSpotifyCallbackSession, UInt16) {
      let session = try #require(
        try await NetworkSpotifyCallbackListener().open() as? NetworkSpotifyCallbackSession)
      let port = try #require(
        URL(string: session.redirectURI).flatMap(\.port).flatMap { UInt16(exactly: $0) })
      return (session, port)
    }

    private func wait(_ session: NetworkSpotifyCallbackSession) -> Task<URL, any Error> {
      let state = self.state
      return Task { @MainActor in
        try await session.callback(accepting: {
          URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems?
            .contains { $0.name == "state" && $0.value == state } ?? false
        })
      }
    }

    private func get(
      _ port: UInt16, target: String = "/callback?code=abc&state=expected-state",
      host: String? = nil
    ) async -> String {
      let hostLine = host ?? "127.0.0.1:\(port)"
      return await request(
        port, "GET \(target) HTTP/1.1\r\nHost: \(hostLine)\r\nConnection: close\r\n\r\n")
    }

    /// Sends `text` and returns the answer, or `"refused"` when nobody listens.
    private func request(_ port: UInt16, _ text: String) async -> String {
      await Task.detached {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return "no socket" }
        defer { close(descriptor) }
        // A server that already closed must not kill the test process with SIGPIPE.
        var noSignal: Int32 = 1
        setsockopt(
          descriptor, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: 3, tv_usec: 0)
        setsockopt(
          descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let connected = withUnsafePointer(to: &address) {
          $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
          }
        }
        guard connected == 0 else { return "refused" }
        _ = text.withCString { send(descriptor, $0, strlen($0), 0) }
        var answer = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
          let count = recv(descriptor, &buffer, buffer.count, 0)
          if count <= 0 { break }
          answer.append(contentsOf: buffer[0..<count])
        }
        return String(decoding: answer, as: UTF8.self)
      }.value
    }

    /// Closing a listener takes effect asynchronously: a late connection is either refused or
    /// accepted and dropped without an answer. Either way nothing answers it.
    private func isUnanswered(_ answer: String) -> Bool {
      answer == "refused" || answer.isEmpty
    }

    @Test(.timeLimit(.minutes(1))) func listensOnTheLoopbackAddressOnAPortOfItsOwn() async throws {
      let (session, port) = try await open()
      defer { session.close() }
      #expect(session.redirectURI == "http://127.0.0.1:\(port)/callback")
      #expect(port > 1023)
      let (other, otherPort) = try await open()
      defer { other.close() }
      #expect(otherPort != port)
    }

    @Test(.timeLimit(.minutes(1))) func takesTheAnswerOfItsAttemptAndClosesAtOnce() async throws {
      let (session, port) = try await open()
      let waiting = wait(session)
      let answer = await get(port)
      #expect(answer.hasPrefix("HTTP/1.1 200 OK"))
      #expect(answer.contains("Cache-Control: no-store"))
      let url = try await waiting.value
      #expect(url.path == "/callback")
      #expect(url.query == "code=abc&state=expected-state")
      // One request only: nobody answers any more.
      #expect(isUnanswered(await get(port)))
      session.close()
    }

    @Test(.timeLimit(.minutes(1))) func otherRequestsGetAnErrorAndChangeNothing() async throws {
      let (session, port) = try await open()
      let waiting = wait(session)
      #expect(await get(port, target: "/callback?code=x&state=wrong").hasPrefix("HTTP/1.1 400"))
      #expect(await get(port, target: "/other?state=expected-state").hasPrefix("HTTP/1.1 404"))
      #expect(await get(port, host: "attacker.example").hasPrefix("HTTP/1.1 400"))
      #expect(
        await request(
          port, "POST /callback?state=expected-state HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\n\r\n"
        )
        .hasPrefix("HTTP/1.1 405"))
      #expect(await request(port, "garbage\r\n\r\n").hasPrefix("HTTP/1.1 400"))

      // Still waiting: the right request is taken afterwards.
      #expect(await get(port).hasPrefix("HTTP/1.1 200"))
      let url = try await waiting.value
      #expect(url.query?.contains("code=abc") == true)
      session.close()
    }

    @Test(.timeLimit(.minutes(1))) func cancellingTheWaitClosesTheSocket() async throws {
      let (session, port) = try await open()
      let waiting = wait(session)
      try await Task.sleep(for: .milliseconds(50))
      waiting.cancel()
      await #expect(throws: CancellationError.self) { try await waiting.value }
      #expect(isUnanswered(await get(port)))
    }

    @Test(.timeLimit(.minutes(1))) func closingTheSessionEndsTheWaitAndTheSocket() async throws {
      let (session, port) = try await open()
      let waiting = wait(session)
      try await Task.sleep(for: .milliseconds(50))
      session.close()
      session.close()
      await #expect(throws: CancellationError.self) { try await waiting.value }
      #expect(isUnanswered(await get(port)))
      await #expect(throws: CancellationError.self) {
        try await session.callback(accepting: { _ in true })
      }
    }
  }
#endif
