#if os(macOS)
  import Darwin
  import Dispatch
  import Foundation
  import Testing

  @testable import PluginLANShare

  private enum LANShareLoopbackError: Error, Sendable, Equatable {
    case timedOut
    case socketFailed(String, Int32)
    case malformedHTTPResponse
  }

  private struct LANShareLoopbackHTTPResponse: Sendable {
    let statusCode: Int
    let headers: String
    let body: Data
  }

  @MainActor
  private final class LANShareLoopbackEventRecorder {
    private struct Waiter {
      let id: UUID
      let predicate: @MainActor (LANShareServerEvent) -> Bool
      let continuation: CheckedContinuation<LANShareServerEvent, any Error>
      let timeoutTask: Task<Void, Never>
    }

    private(set) var events: [LANShareServerEvent] = []
    private var waiters: [Waiter] = []

    func record(_ event: LANShareServerEvent) {
      events.append(event)
      var remaining: [Waiter] = []
      var matched: [Waiter] = []
      for waiter in waiters {
        if waiter.predicate(event) {
          matched.append(waiter)
        } else {
          remaining.append(waiter)
        }
      }
      waiters = remaining
      for waiter in matched {
        waiter.timeoutTask.cancel()
        waiter.continuation.resume(returning: event)
      }
    }

    func downloadCompletedCount(for sessionID: UUID) -> Int {
      events.count { $0 == .downloadCompleted(sessionID: sessionID) }
    }

    func waitForEvent(
      timeout: Duration = .seconds(5),
      matching predicate: @escaping @MainActor (LANShareServerEvent) -> Bool
    ) async throws -> LANShareServerEvent {
      if let existing = events.first(where: predicate) {
        return existing
      }
      let waiterID = UUID()
      return try await withCheckedThrowingContinuation { continuation in
        let timeoutTask = Task { @MainActor [weak self] in
          do {
            try await Task.sleep(for: timeout)
          } catch {
            return
          }
          guard let self,
            let index = self.waiters.firstIndex(where: { $0.id == waiterID })
          else {
            return
          }
          let waiter = self.waiters.remove(at: index)
          waiter.continuation.resume(throwing: LANShareLoopbackError.timedOut)
        }
        waiters.append(
          Waiter(
            id: waiterID,
            predicate: predicate,
            continuation: continuation,
            timeoutTask: timeoutTask
          )
        )
      }
    }

    func cancelAll() {
      let pending = waiters
      waiters.removeAll()
      for waiter in pending {
        waiter.timeoutTask.cancel()
        waiter.continuation.resume(throwing: LANShareLoopbackError.timedOut)
      }
    }
  }

  private enum LANShareLoopbackClient {
    static func send(
      port: UInt16,
      rawRequest: String,
      timeoutSeconds: Int = 5
    ) async throws -> LANShareLoopbackHTTPResponse {
      try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global(qos: .utility).async {
          do {
            let response = try performRequest(
              port: port,
              rawRequest: rawRequest,
              timeoutSeconds: timeoutSeconds
            )
            continuation.resume(returning: response)
          } catch {
            continuation.resume(throwing: error)
          }
        }
      }
    }

    private static func performRequest(
      port: UInt16,
      rawRequest: String,
      timeoutSeconds: Int
    ) throws -> LANShareLoopbackHTTPResponse {
      let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
      guard fd >= 0 else {
        throw LANShareLoopbackError.socketFailed("socket", errno)
      }
      defer { _ = Darwin.close(fd) }

      var timeout = timeval(tv_sec: timeoutSeconds, tv_usec: 0)
      _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
      _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
      var noSigPipe: Int32 = 1
      _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

      var addr = sockaddr_in()
      addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
      addr.sin_family = sa_family_t(AF_INET)
      addr.sin_port = port.bigEndian
      addr.sin_addr = in_addr(s_addr: UInt32(0x7F00_0001).bigEndian)

      let connectResult = withUnsafePointer(to: &addr) { ptr in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPtr in
          Darwin.connect(fd, sockaddrPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
      }
      guard connectResult == 0 else {
        throw LANShareLoopbackError.socketFailed("connect", errno)
      }

      let requestData = Data(rawRequest.utf8)
      try requestData.withUnsafeBytes { rawBuffer in
        guard let base = rawBuffer.baseAddress else { return }
        var totalSent = 0
        while totalSent < rawBuffer.count {
          let sent = Darwin.send(fd, base.advanced(by: totalSent), rawBuffer.count - totalSent, 0)
          if sent < 0 {
            if errno == EINTR { continue }
            throw LANShareLoopbackError.socketFailed("send", errno)
          }
          if sent == 0 {
            throw LANShareLoopbackError.socketFailed("send", EPIPE)
          }
          totalSent += sent
        }
      }

      var received = Data()
      var buffer = [UInt8](repeating: 0, count: 16_384)
      while true {
        let count = buffer.withUnsafeMutableBytes { rawBuffer in
          Darwin.recv(fd, rawBuffer.baseAddress, rawBuffer.count, 0)
        }
        if count > 0 {
          received.append(contentsOf: buffer[..<count])
        } else if count == 0 {
          break
        } else if errno == EINTR {
          continue
        } else {
          throw LANShareLoopbackError.socketFailed("recv", errno)
        }
      }

      let separator = Data([0x0D, 0x0A, 0x0D, 0x0A])
      guard let range = received.range(of: separator) else {
        throw LANShareLoopbackError.malformedHTTPResponse
      }
      let headers = String(decoding: received[..<range.lowerBound], as: UTF8.self)
      guard let statusLine = headers.split(separator: "\r\n", maxSplits: 1).first else {
        throw LANShareLoopbackError.malformedHTTPResponse
      }
      let statusParts = statusLine.split(separator: " ")
      guard statusParts.count >= 2, let statusCode = Int(statusParts[1]) else {
        throw LANShareLoopbackError.malformedHTTPResponse
      }
      return LANShareLoopbackHTTPResponse(
        statusCode: statusCode,
        headers: headers,
        body: Data(received[range.upperBound...])
      )
    }
  }

  @MainActor
  @Suite("LANShareLoopback")
  struct LANShareLoopbackTests {
    private let validToken = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijk012345"
    private let wrongToken = "ZBCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijk012345"

    private func httpRequest(method: String, target: String, port: UInt16) -> String {
      "\(method) \(target) HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nConnection: close\r\n\r\n"
    }

    private func makeTempFile(named name: String, contents: Data) throws -> (URL, URL) {
      let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("lan-share-loopback-\(UUID().uuidString)", isDirectory: true)
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      let fileURL = dir.appendingPathComponent(name)
      try contents.write(to: fileURL)
      return (dir, fileURL)
    }

    @Test("Default server refuses loopback bind address")
    func defaultServerRejectsLoopback() throws {
      let (tempDir, fileURL) = try makeTempFile(
        named: "hello.txt",
        contents: Data("loopback".utf8)
      )
      defer { try? FileManager.default.removeItem(at: tempDir) }

      let handle = try SystemLANShareFileOpener().openPinnedRegularFile(at: fileURL)
      defer { handle.close() }

      let server = NetworkLANShareServer()
      defer { server.stop() }

      let config = LANShareServerSessionConfig(
        sessionID: UUID(),
        bindAddress: "127.0.0.1",
        token: validToken,
        filename: handle.displayName,
        byteCount: handle.byteCount,
        fileHandle: handle
      )
      #expect(throws: NetworkLANShareServerError.invalidBindAddress("127.0.0.1")) {
        try server.start(config: config) { _ in }
      }
    }

    @Test("Small file loopback: 404 wrong token/traversal, HEAD sends 0 bytes, GET sends full body")
    func smallFileValidationHeadAndGet() async throws {
      let payload = Data("hello loopback LAN share\n".utf8)
      let (tempDir, fileURL) = try makeTempFile(named: "hello.txt", contents: payload)
      defer { try? FileManager.default.removeItem(at: tempDir) }

      let handle = try SystemLANShareFileOpener().openPinnedRegularFile(at: fileURL)
      defer { handle.close() }

      let server = NetworkLANShareServer(allowLoopbackForTesting: true)
      let recorder = LANShareLoopbackEventRecorder()
      defer {
        recorder.cancelAll()
        server.stop()
      }

      let sessionID = UUID()
      let config = LANShareServerSessionConfig(
        sessionID: sessionID,
        bindAddress: "127.0.0.1",
        token: validToken,
        filename: handle.displayName,
        byteCount: handle.byteCount,
        fileHandle: handle
      )
      try server.start(config: config) { event in
        recorder.record(event)
      }

      let readyEvent = try await recorder.waitForEvent { event in
        switch event {
        case .ready(let id, _), .listenerFailed(let id, _):
          id == sessionID
        case .downloadCompleted:
          false
        }
      }
      guard case .ready(_, let port) = readyEvent else {
        Issue.record("Expected .ready event, got \(readyEvent)")
        return
      }

      let wrongResponse = try await LANShareLoopbackClient.send(
        port: port,
        rawRequest: httpRequest(method: "GET", target: "/download/\(wrongToken)", port: port)
      )
      #expect(wrongResponse.statusCode == 404)

      let traversalResponse = try await LANShareLoopbackClient.send(
        port: port,
        rawRequest: httpRequest(method: "GET", target: "/download/../etc/passwd", port: port)
      )
      #expect(traversalResponse.statusCode == 404)

      let headResponse = try await LANShareLoopbackClient.send(
        port: port,
        rawRequest: httpRequest(method: "HEAD", target: "/download/\(validToken)", port: port)
      )
      #expect(headResponse.statusCode == 200)
      #expect(headResponse.body.isEmpty)
      await Task.yield()
      #expect(recorder.downloadCompletedCount(for: sessionID) == 0)

      let getResponse = try await LANShareLoopbackClient.send(
        port: port,
        rawRequest: httpRequest(method: "GET", target: "/download/\(validToken)", port: port)
      )
      #expect(getResponse.statusCode == 200)
      #expect(getResponse.body == payload)

      _ = try await recorder.waitForEvent { event in
        event == .downloadCompleted(sessionID: sessionID)
      }
      #expect(recorder.downloadCompletedCount(for: sessionID) == 1)
    }

    @Test("Multi-chunk file loopback streams exact 150,000-byte payload and emits completion")
    func multiChunkFileGetStreamsExactPayload() async throws {
      let byteCount = 150_000
      let payload = Data((0..<byteCount).map { UInt8(($0 &* 31 &+ 17) & 0xFF) })
      let (tempDir, fileURL) = try makeTempFile(named: "chunked.bin", contents: payload)
      defer { try? FileManager.default.removeItem(at: tempDir) }

      let handle = try SystemLANShareFileOpener().openPinnedRegularFile(at: fileURL)
      defer { handle.close() }

      let server = NetworkLANShareServer(allowLoopbackForTesting: true)
      let recorder = LANShareLoopbackEventRecorder()
      defer {
        recorder.cancelAll()
        server.stop()
      }

      let sessionID = UUID()
      let config = LANShareServerSessionConfig(
        sessionID: sessionID,
        bindAddress: "127.0.0.1",
        token: validToken,
        filename: handle.displayName,
        byteCount: handle.byteCount,
        fileHandle: handle
      )
      try server.start(config: config) { event in
        recorder.record(event)
      }

      let readyEvent = try await recorder.waitForEvent { event in
        switch event {
        case .ready(let id, _), .listenerFailed(let id, _):
          id == sessionID
        case .downloadCompleted:
          false
        }
      }
      guard case .ready(_, let port) = readyEvent else {
        Issue.record("Expected .ready event, got \(readyEvent)")
        return
      }

      let getResponse = try await LANShareLoopbackClient.send(
        port: port,
        rawRequest: httpRequest(method: "GET", target: "/download/\(validToken)", port: port)
      )
      #expect(getResponse.statusCode == 200)
      #expect(getResponse.body.count == byteCount)
      #expect(getResponse.body == payload)

      _ = try await recorder.waitForEvent { event in
        event == .downloadCompleted(sessionID: sessionID)
      }
      #expect(recorder.downloadCompletedCount(for: sessionID) == 1)
    }
  }
#endif
