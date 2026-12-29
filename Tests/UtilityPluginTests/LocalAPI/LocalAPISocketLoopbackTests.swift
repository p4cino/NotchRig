import Foundation
import NotchCore
import NotchPluginSDK
import NotchTestSupport
import Testing

@testable import PluginLocalAPI

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif

@Suite("LocalAPISocketLoopback")
struct LocalAPISocketLoopbackTests {
  @Test @MainActor func loopbackSupportsAllCommandsAndCreates0600Socket() async throws {
    let socketPath = shortTempSocketPath()
    defer { _ = unlink(socketPath) }

    let hub = NotchHub(store: InMemoryStore())
    try hub.plugins.register(LocalAPIPlugin.self) {
      LocalAPIPlugin(
        socketPathProvider: { socketPath },
        serverFactory: { LocalAPISocketServer(path: $0) }
      )
    }
    hub.plugins.setEnabled(true, for: LocalAPIPlugin.manifest.id)
    defer { hub.plugins.setEnabled(false, for: LocalAPIPlugin.manifest.id) }

    var info = stat()
    #expect(lstat(socketPath, &info) == 0)
    #expect((info.st_mode & S_IFMT) == S_IFSOCK)
    #expect((info.st_mode & 0o777) == 0o600)
    #expect(info.st_uid == getuid())

    let ping = try await sendOffMainActor(.ping, to: socketPath)
    #expect(ping == .ok(version: LocalAPIProtocol.protocolVersion))

    #expect(
      try await sendOffMainActor(
        .publish(
          LocalPublishRequest(
            key: "t", title: "Text", kind: .text, text: "Ready", ttlSeconds: 60
          )
        ),
        to: socketPath
      ).status == .ok
    )
    #expect(
      try await sendOffMainActor(
        .publish(
          LocalPublishRequest(
            key: "p", title: "Prog", systemImage: "hammer.fill", kind: .progress, value: 0.5
          )
        ),
        to: socketPath
      ).status == .ok
    )
    #expect(
      try await sendOffMainActor(
        .publish(
          LocalPublishRequest(
            key: "c", title: "CD", kind: .countdown, seconds: 30
          )
        ),
        to: socketPath
      ).status == .ok
    )
    #expect(
      try await sendOffMainActor(
        .publish(
          LocalPublishRequest(key: "e", title: "Elapsed", kind: .elapsed)
        ),
        to: socketPath
      ).status == .ok
    )

    let list = try await sendOffMainActor(.list, to: socketPath)
    #expect(list.status == .ok)
    #expect(list.activities?.map(\.key) == ["t", "p", "c", "e"])

    #expect(try await sendOffMainActor(.end(key: "p"), to: socketPath).status == .ok)
    let afterEnd = try await sendOffMainActor(.list, to: socketPath)
    #expect(afterEnd.activities?.map(\.key) == ["t", "c", "e"])

    #expect(try await sendOffMainActor(.clear, to: socketPath).status == .ok)
    let afterClear = try await sendOffMainActor(.list, to: socketPath)
    #expect(afterClear.activities?.isEmpty == true)

    hub.plugins.setEnabled(false, for: LocalAPIPlugin.manifest.id)
    #expect(lstat(socketPath, &info) != 0)
    #expect(errno == ENOENT)
  }

  @Test func rejectsOversizedFrameMalformedJSONAndClampsCriticalPriority() throws {
    let socketPath = shortTempSocketPath()
    defer { _ = unlink(socketPath) }

    let server = LocalAPISocketServer(path: socketPath)
    try server.start { request in
      if case .publish(let payload) = request {
        let priority = payload.priority?.rawValue ?? "none"
        return .ok(
          activities: [
            LocalActivitySnapshot(
              key: payload.key,
              title: payload.title,
              systemImage: payload.systemImage ?? LocalAPIProtocol.defaultSystemImage,
              kind: payload.kind,
              text: priority,
              priority: payload.priority ?? .standard
            )
          ]
        )
      }
      return .ok(version: LocalAPIProtocol.protocolVersion)
    }
    defer { server.stop() }

    // Oversized frame (> 64 KiB) rejected with error response.
    let oversized = Data(repeating: 0x78, count: LocalAPIProtocol.maxLineBytes + 10) + Data([0x0A])
    let oversizedResponse = try sendRaw(oversized, to: socketPath)
    #expect(oversizedResponse.status == .error)

    // Malformed JSON rejected with error response.
    let malformedResponse = try sendRaw(Data("{not-json\n".utf8), to: socketPath)
    #expect(malformedResponse.status == .error)

    // Raw "critical" priority is clamped to timeSensitive.
    let criticalPayload = Data(
      """
      {"command":"publish","key":"crit","title":"Crit","kind":"text","text":"hi","priority":"critical"}

      """.utf8
    )
    let criticalResponse = try sendRaw(criticalPayload, to: socketPath)
    #expect(criticalResponse.status == .ok)
    #expect(criticalResponse.activities?.first?.priority == .timeSensitive)
  }

  @Test func refusesSymlinkRegularFileAndSymlinkParent() throws {
    let baseDir = "/tmp/nh-d-\(shortToken())"
    let linkDir = "/tmp/nh-l-\(shortToken())"
    let targetFile = "\(baseDir)/target.sock"
    let symlinkSocket = "\(baseDir)/sym.sock"
    let regularFile = "\(baseDir)/reg.sock"
    let socketInLinkDir = "\(linkDir)/api.sock"
    defer {
      _ = unlink(symlinkSocket)
      _ = unlink(regularFile)
      _ = unlink(targetFile)
      _ = unlink(linkDir)
      _ = rmdir(baseDir)
    }

    #expect(mkdir(baseDir, 0o700) == 0)
    #expect(symlink(baseDir, linkDir) == 0)
    #expect(symlink(targetFile, symlinkSocket) == 0)
    #expect(FileManager.default.createFile(atPath: regularFile, contents: Data("x".utf8)))

    let symlinkServer = LocalAPISocketServer(path: symlinkSocket)
    #expect(throws: LocalAPISocketError.symlinkRefused(symlinkSocket)) {
      try symlinkServer.start { _ in .ok() }
    }
    #expect(throws: LocalAPISocketError.symlinkRefused(symlinkSocket)) {
      _ = try LocalAPISocketClient.send(.ping, to: symlinkSocket)
    }

    let regularServer = LocalAPISocketServer(path: regularFile)
    #expect(throws: LocalAPISocketError.notASocket(regularFile)) {
      try regularServer.start { _ in .ok() }
    }
    #expect(throws: LocalAPISocketError.notASocket(regularFile)) {
      _ = try LocalAPISocketClient.send(.ping, to: regularFile)
    }

    let linkParentServer = LocalAPISocketServer(path: socketInLinkDir)
    #expect(throws: LocalAPISocketError.parentIsSymlink(linkDir)) {
      try linkParentServer.start { _ in .ok() }
    }
  }

  @Test func creates0700ParentReplacesStaleSocketAndPreservesReplacedFileOnStop() throws {
    let parentDir = "/tmp/nh-p-\(shortToken())"
    let socketPath = "\(parentDir)/api.sock"
    defer {
      _ = unlink(socketPath)
      _ = rmdir(parentDir)
    }

    // Create a stale socket first.
    #expect(mkdir(parentDir, 0o755) == 0)
    let staleFD = socket(AF_UNIX, SOCK_STREAM, 0)
    #expect(staleFD >= 0)
    var address = try LocalAPISocketPath.makeSockAddrUn(path: socketPath)
    let bound = withUnsafePointer(to: &address) { ptr in
      ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
        bind(staleFD, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    #expect(bound == 0)
    close(staleFD)

    let server = LocalAPISocketServer(path: socketPath)
    try server.start { _ in .ok(version: 1) }

    var parentStat = stat()
    #expect(lstat(parentDir, &parentStat) == 0)
    #expect((parentStat.st_mode & 0o777) == 0o700)

    #expect(try LocalAPISocketClient.send(.ping, to: socketPath).status == .ok)

    // Replace the socket file with a regular file before stop(); stop() must NOT unlink it.
    #expect(unlink(socketPath) == 0)
    #expect(FileManager.default.createFile(atPath: socketPath, contents: Data("keep".utf8)))
    server.stop()

    var replacementStat = stat()
    #expect(lstat(socketPath, &replacementStat) == 0)
    #expect((replacementStat.st_mode & S_IFMT) == S_IFREG)
  }

  @Test func rejectsSocketPathExceedingSunPathCapacity() {
    let maxBytes = LocalAPISocketPath.sunPathCapacity - 1
    let tooLong = "/tmp/" + String(repeating: "a", count: maxBytes)
    #expect(throws: (any Error).self) {
      try LocalAPISocketPath.validate(tooLong)
    }
  }

  private func sendOffMainActor(
    _ request: LocalAPIRequest,
    to path: String
  ) async throws -> LocalAPIResponse {
    try await Task.detached {
      try LocalAPISocketClient.send(request, to: path)
    }.value
  }

  private func shortTempSocketPath() -> String {
    "/tmp/nh-\(shortToken()).sock"
  }

  private func shortToken() -> String {
    String(UUID().uuidString.prefix(8)).lowercased()
  }

  private func sendRaw(_ bytes: Data, to path: String) throws -> LocalAPIResponse {
    #if canImport(Darwin)
      let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    #else
      let fd = socket(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0)
    #endif
    #expect(fd >= 0)
    defer { close(fd) }

    #if canImport(Darwin)
      var one: Int32 = 1
      _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
    #endif

    var tv = timeval(tv_sec: 5, tv_usec: 0)
    _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

    var address = try LocalAPISocketPath.makeSockAddrUn(path: path)
    let connected = withUnsafePointer(to: &address) { ptr in
      ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
        connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    #expect(connected == 0)

    var offset = 0
    bytes.withUnsafeBytes { rawBuffer in
      guard let base = rawBuffer.baseAddress else { return }
      while offset < rawBuffer.count {
        #if canImport(Darwin)
          let sent = send(fd, base.advanced(by: offset), rawBuffer.count - offset, 0)
        #else
          let sent = send(
            fd, base.advanced(by: offset), rawBuffer.count - offset, Int32(MSG_NOSIGNAL))
        #endif
        if sent <= 0 {
          if sent < 0 && errno == EINTR { continue }
          break
        }
        offset += sent
      }
    }

    var received = Data()
    var scratch = [UInt8](repeating: 0, count: 4096)
    while true {
      let count = scratch.withUnsafeMutableBytes { rawBuffer -> Int in
        guard let base = rawBuffer.baseAddress else { return -1 }
        return recv(fd, base, rawBuffer.count, 0)
      }
      if count > 0 {
        received.append(contentsOf: scratch[0..<count])
        if let newline = received.firstIndex(of: 0x0A) {
          return try LocalAPIResponse.decodeLine(Data(received.prefix(through: newline)))
        }
      } else if count < 0 && errno == EINTR {
        continue
      } else {
        break
      }
    }
    throw LocalAPISocketError.unexpectedEOF
  }
}
