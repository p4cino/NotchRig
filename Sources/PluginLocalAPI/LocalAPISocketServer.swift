import Foundation
import Synchronization

#if canImport(Darwin)
  import Darwin
  import Dispatch
#elseif canImport(Glibc)
  // swift-corelibs-libdispatch does not mark its source types `Sendable`.
  @preconcurrency import Dispatch
  import Glibc
#endif

/// Errors thrown while validating, binding, connecting to, or communicating over the Unix socket.
public enum LocalAPISocketError: Error, Equatable, LocalizedError, Sendable {
  case emptyPath
  case pathContainsNul
  case pathTooLong(length: Int, maxLength: Int, path: String)
  case parentIsSymlink(String)
  case parentNotDirectory(String)
  case parentWrongOwner(String)
  case symlinkRefused(String)
  case notASocket(String)
  case wrongOwner(String)
  case insecurePermissions(String)
  case peerUIDMismatch
  case socketNotFound(String)
  case systemCallFailed(operation: String, errno: Int32)
  case alreadyStarted
  case invalidFrame(String)
  case responseTooLarge
  case unexpectedEOF

  public var errorDescription: String? {
    switch self {
    case .emptyPath:
      "Socket path must not be empty."
    case .pathContainsNul:
      "Socket path must not contain NUL bytes."
    case .pathTooLong(let length, let maxLength, let path):
      "Socket path '\(path)' is \(length) UTF-8 bytes, exceeding the \(maxLength)-byte sun_path limit. Set NOTCH_API_SOCKET to a shorter path."
    case .parentIsSymlink(let path):
      "Refusing socket parent directory because it is a symlink: \(path)"
    case .parentNotDirectory(let path):
      "Socket parent path is not a directory: \(path)"
    case .parentWrongOwner(let path):
      "Socket parent directory is not owned by the current user: \(path)"
    case .symlinkRefused(let path):
      "Refusing socket path because it is a symlink: \(path)"
    case .notASocket(let path):
      "Refusing existing non-socket file at path: \(path)"
    case .wrongOwner(let path):
      "Refusing socket owned by another user: \(path)"
    case .insecurePermissions(let path):
      "Refusing socket with group or world permissions (expected 0600): \(path)"
    case .peerUIDMismatch:
      "Peer UID does not match current user."
    case .socketNotFound(let path):
      "No NotchRig Local API socket found at \(path). Is NotchRig running with Local API enabled?"
    case .systemCallFailed(let operation, let code):
      "\(operation) failed: \(String(cString: strerror(code))) (\(code))."
    case .alreadyStarted:
      "Local API socket server is already started."
    case .invalidFrame(let message):
      message
    case .responseTooLarge:
      "Server response exceeded \(LocalAPIProtocol.maxLineBytes) bytes."
    case .unexpectedEOF:
      "Socket closed before a complete response line was received."
    }
  }
}

/// Resolves and validates `AF_UNIX` socket paths within platform `sun_path` capacity.
public enum LocalAPISocketPath {
  public static let environmentKey = "NOTCH_API_SOCKET"

  /// Platform `sockaddr_un.sun_path` capacity (including trailing NUL byte).
  public static var sunPathCapacity: Int {
    let probe = sockaddr_un()
    return MemoryLayout.size(ofValue: probe.sun_path)
  }

  /// Resolves the socket path from `NOTCH_API_SOCKET` if set and non-empty, else the default path.
  public static func defaultPath() -> String {
    if let override = ProcessInfo.processInfo.environment[environmentKey], !override.isEmpty {
      return override
    }
    return defaultPathWithoutEnv()
  }

  /// Default per-user socket path ignoring `NOTCH_API_SOCKET`.
  public static func defaultPathWithoutEnv() -> String {
    #if os(macOS)
      return FileManager.default.homeDirectoryForCurrentUser
        .appending(path: "Library/Application Support/NotchRig/api.sock")
        .path(percentEncoded: false)
    #else
      if let runtimeDir = ProcessInfo.processInfo.environment["XDG_RUNTIME_DIR"],
        !runtimeDir.isEmpty
      {
        return URL(filePath: runtimeDir)
          .appending(path: "notchrig/api.sock")
          .path(percentEncoded: false)
      }
      return FileManager.default.homeDirectoryForCurrentUser
        .appending(path: ".local/share/notchrig/api.sock")
        .path(percentEncoded: false)
    #endif
  }

  /// Validates that `path` is non-empty, contains no NUL byte, and fits in `sun_path`.
  @discardableResult
  public static func validate(_ path: String) throws -> String {
    guard !path.isEmpty else {
      throw LocalAPISocketError.emptyPath
    }
    guard !path.utf8.contains(0) else {
      throw LocalAPISocketError.pathContainsNul
    }
    let capacity = sunPathCapacity
    let maxBytes = capacity - 1
    let length = path.utf8.count
    guard length < capacity else {
      throw LocalAPISocketError.pathTooLong(length: length, maxLength: maxBytes, path: path)
    }
    return path
  }

  static func makeSockAddrUn(path: String) throws -> sockaddr_un {
    try validate(path)
    var address = sockaddr_un()
    #if canImport(Darwin)
      address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    #endif
    address.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8)
    withUnsafeMutableBytes(of: &address.sun_path) { buffer in
      buffer.initializeMemory(as: UInt8.self, repeating: 0)
      for (offset, byte) in bytes.enumerated() {
        buffer[offset] = byte
      }
    }
    return address
  }
}

private final class LockedBox<Value: Sendable>: Sendable {
  private let mutex: Mutex<Value>

  init(_ value: Value) {
    self.mutex = Mutex(value)
  }

  func withLock<Result: ~Copyable, E: Error>(
    _ body: (inout sending Value) throws(E) -> sending Result
  ) throws(E) -> sending Result {
    try mutex.withLock(body)
  }
}

/// Process-local serialization around temporary `umask(0o077)` during `bind()`.
/// Preserves owner execute bit (`0o100`) so concurrent `mkdir` calls never lose traversal access,
/// while blocking all group/other bits (`0o077`) with zero world-accessible window.
private let umaskLock = Mutex<Void>(())

/// Event-driven, same-UID `AF_UNIX` NDJSON server running off the main actor.
final class LocalAPISocketServer: LocalAPIServerControlling, Sendable {
  nonisolated static let maxConcurrentClients = 8
  nonisolated static let clientDeadlineSeconds: Int = 5
  private nonisolated static let listenBacklog: Int32 = 16
  private nonisolated static let readChunkSize = 8_192

  let path: String

  private let queue = DispatchQueue(label: "dev.notchrig.local-api.socket", qos: .utility)
  private let group = DispatchGroup()
  private let registry = LockedBox<ServerState>(ServerState())

  private struct BoundIdentity: Sendable {
    let device: dev_t
    let inode: ino_t
  }

  private struct ClientEntry: Sendable {
    let cancel: @Sendable () -> Void
    /// Resumes a descriptor source this entry owns. Set once the source exists; every source is
    /// created already resumed, so a client that is dropped before its handlers are installed
    /// cannot leave a suspended object for libdispatch to trap on release.
    let resume: @Sendable () -> Void
  }

  private struct ServerState: Sendable {
    var isStarted = false
    var isStopped = false
    var acceptCancel: (@Sendable () -> Void)?
    var boundIdentity: BoundIdentity?
    var clients: [UUID: ClientEntry] = [:]
  }

  private struct ClientIOState: Sendable {
    let fd: Int32
    var openFDSourceCount: Int
    var readBuffer = Data()
    var writeBuffer = Data()
    var writeOffset = 0
    var requestFinished = false
    var isClosing = false
    var cancelAll: (@Sendable () -> Void)?
    /// Resumes the client's descriptor sources once their handlers are installed. `nil` after the
    /// sources are running, so a stop that races setup cannot resume twice.
    var resumeAll: (@Sendable () -> Void)?
    var writeCancel: (@Sendable () -> Void)?
  }

  nonisolated init(path: String) {
    self.path = path
  }

  deinit {
    stop()
  }

  nonisolated func start(
    handler: @escaping @MainActor @Sendable (LocalAPIRequest) -> LocalAPIResponse
  ) throws {
    try LocalAPISocketPath.validate(path)

    let alreadyStarted = registry.withLock { state -> Bool in
      if state.isStarted { return true }
      state.isStarted = true
      state.isStopped = false
      return false
    }
    guard !alreadyStarted else {
      throw LocalAPISocketError.alreadyStarted
    }

    do {
      let (listenFD, identity) = try Self.bindSecureSocket(at: path)
      let queue = self.queue
      let group = self.group
      let registry = self.registry
      let path = self.path

      let acceptSource = Self.makeAcceptSource(
        listenFD: listenFD,
        queue: queue,
        group: group,
        registry: registry,
        handler: handler
      )

      let shouldStopImmediately = registry.withLock { state -> Bool in
        if state.isStopped {
          return true
        }
        state.boundIdentity = identity
        state.acceptCancel = { acceptSource.cancel() }
        return false
      }

      group.enter()
      acceptSource.resume()

      if shouldStopImmediately {
        acceptSource.cancel()
        group.wait()
        Self.unlinkIfOwned(path: path, identity: identity)
      }
    } catch {
      registry.withLock { state in
        state.isStopped = true
        state.acceptCancel = nil
        state.boundIdentity = nil
      }
      throw error
    }
  }

  /// Synchronously stops accepting, closes all client and listen descriptors, and unlinks the
  /// socket file if it still matches the bound `(st_dev, st_ino)`.
  nonisolated func stop() {
    let teardown = registry.withLock {
      state -> (
        acceptCancel: (@Sendable () -> Void)?,
        clients: [ClientEntry],
        identity: BoundIdentity?
      ) in
      state.isStopped = true
      let accept = state.acceptCancel
      state.acceptCancel = nil
      let clients = Array(state.clients.values)
      state.clients.removeAll()
      let identity = state.boundIdentity
      state.boundIdentity = nil
      return (accept, clients, identity)
    }

    guard teardown.acceptCancel != nil || !teardown.clients.isEmpty || teardown.identity != nil
    else {
      return
    }

    teardown.acceptCancel?()
    // `cancel()` releases a descriptor source for good; `resume()` is only needed for a source that
    // was still suspended, and resuming an already cancelled source is a no-op. This ordering lets a
    // client registered before its handlers were installed still release cleanly.
    for client in teardown.clients {
      client.resume()
      client.cancel()
    }
    group.wait()

    if let identity = teardown.identity {
      Self.unlinkIfOwned(path: path, identity: identity)
    }
  }

  // MARK: - Socket Setup & Security Checks

  private nonisolated static func bindSecureSocket(at path: String) throws -> (Int32, BoundIdentity)
  {
    try ensureParentDirectory(for: path)
    try removeStaleSocketIfSafe(at: path)

    let fd = try createStreamSocket()
    var closeOnError = true
    defer {
      if closeOnError { close(fd) }
    }

    try configureCloseOnExec(fd)
    try configureNonBlocking(fd)
    configureNoSigPipe(fd)

    var address = try LocalAPISocketPath.makeSockAddrUn(path: path)
    let bindResult = umaskLock.withLock { _ -> Int32 in
      let previousMask = umask(0o077)
      defer { umask(previousMask) }
      return withUnsafePointer(to: &address) { ptr in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
          bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
      }
    }
    guard bindResult == 0 else {
      throw LocalAPISocketError.systemCallFailed(operation: "bind", errno: errno)
    }

    if chmod(path, 0o600) != 0 {
      let code = errno
      unlink(path)
      throw LocalAPISocketError.systemCallFailed(operation: "chmod", errno: code)
    }

    var boundStat = stat()
    guard path.withCString({ lstat($0, &boundStat) == 0 }) else {
      let code = errno
      unlink(path)
      throw LocalAPISocketError.systemCallFailed(operation: "lstat", errno: code)
    }
    guard (boundStat.st_mode & S_IFMT) == S_IFSOCK else {
      unlink(path)
      throw LocalAPISocketError.notASocket(path)
    }
    guard boundStat.st_uid == getuid() else {
      unlink(path)
      throw LocalAPISocketError.wrongOwner(path)
    }
    guard (boundStat.st_mode & 0o777) == 0o600 else {
      unlink(path)
      throw LocalAPISocketError.insecurePermissions(path)
    }

    guard listen(fd, listenBacklog) == 0 else {
      let code = errno
      unlink(path)
      throw LocalAPISocketError.systemCallFailed(operation: "listen", errno: code)
    }

    closeOnError = false
    return (fd, BoundIdentity(device: boundStat.st_dev, inode: boundStat.st_ino))
  }

  private nonisolated static func ensureParentDirectory(for socketPath: String) throws {
    let parentPath = URL(filePath: socketPath).deletingLastPathComponent()
      .path(percentEncoded: false)
      .trimmingTrailingSlashesIfNeeded()

    if isSystemStickyTempRoot(parentPath) {
      return
    }

    var info = stat()
    if parentPath.withCString({ lstat($0, &info) == 0 }) {
      let fileType = info.st_mode & S_IFMT
      if fileType == S_IFLNK {
        throw LocalAPISocketError.parentIsSymlink(parentPath)
      }
      guard fileType == S_IFDIR else {
        throw LocalAPISocketError.parentNotDirectory(parentPath)
      }
      guard info.st_uid == getuid() else {
        throw LocalAPISocketError.parentWrongOwner(parentPath)
      }
      if (info.st_mode & 0o777) != 0o700 {
        guard parentPath.withCString({ chmod($0, 0o700) == 0 }) else {
          throw LocalAPISocketError.systemCallFailed(operation: "chmod", errno: errno)
        }
      }
      return
    }

    guard errno == ENOENT else {
      throw LocalAPISocketError.systemCallFailed(operation: "lstat", errno: errno)
    }

    try createDirectories0700(at: parentPath)
  }

  private nonisolated static func createDirectories0700(at path: String) throws {
    let url = URL(filePath: path)
    var toCreate: [String] = []
    var current = url.path(percentEncoded: false).trimmingTrailingSlashesIfNeeded()

    while current != "/" && !current.isEmpty {
      var info = stat()
      if current.withCString({ lstat($0, &info) == 0 }) {
        let fileType = info.st_mode & S_IFMT
        if isSystemStickyTempRoot(current) {
          break
        }
        if fileType == S_IFLNK {
          throw LocalAPISocketError.parentIsSymlink(current)
        }
        guard fileType == S_IFDIR else {
          throw LocalAPISocketError.parentNotDirectory(current)
        }
        break
      }
      guard errno == ENOENT else {
        throw LocalAPISocketError.systemCallFailed(operation: "lstat", errno: errno)
      }
      toCreate.append(current)
      current = URL(filePath: current).deletingLastPathComponent()
        .path(percentEncoded: false)
        .trimmingTrailingSlashesIfNeeded()
    }

    for directory in toCreate.reversed() {
      guard directory.withCString({ mkdir($0, 0o700) == 0 || errno == EEXIST }) else {
        throw LocalAPISocketError.systemCallFailed(operation: "mkdir", errno: errno)
      }
      var info = stat()
      guard directory.withCString({ lstat($0, &info) == 0 }) else {
        throw LocalAPISocketError.systemCallFailed(operation: "lstat", errno: errno)
      }
      let fileType = info.st_mode & S_IFMT
      if fileType == S_IFLNK {
        throw LocalAPISocketError.parentIsSymlink(directory)
      }
      guard fileType == S_IFDIR else {
        throw LocalAPISocketError.parentNotDirectory(directory)
      }
      guard info.st_uid == getuid() else {
        throw LocalAPISocketError.parentWrongOwner(directory)
      }
      guard directory.withCString({ chmod($0, 0o700) == 0 }) else {
        throw LocalAPISocketError.systemCallFailed(operation: "chmod", errno: errno)
      }
    }
  }

  /// On macOS `/tmp` is a symlink to `/private/tmp`; allow sticky root-owned temp roots without
  /// chmodding them, while still rejecting any symlink subdirectory inside them.
  private nonisolated static func isSystemStickyTempRoot(_ path: String) -> Bool {
    guard path == "/tmp" || path == "/private/tmp" else { return false }
    var info = stat()
    guard path.withCString({ stat($0, &info) == 0 }) else { return false }
    let isDirectory = (info.st_mode & S_IFMT) == S_IFDIR
    let isSticky = (info.st_mode & S_ISVTX) != 0
    return isDirectory && isSticky && info.st_uid == 0
  }

  private nonisolated static func removeStaleSocketIfSafe(at path: String) throws {
    var info = stat()
    guard path.withCString({ lstat($0, &info) == 0 }) else {
      if errno == ENOENT { return }
      throw LocalAPISocketError.systemCallFailed(operation: "lstat", errno: errno)
    }

    let fileType = info.st_mode & S_IFMT
    if fileType == S_IFLNK {
      throw LocalAPISocketError.symlinkRefused(path)
    }
    guard fileType == S_IFSOCK else {
      throw LocalAPISocketError.notASocket(path)
    }
    guard info.st_uid == getuid() else {
      throw LocalAPISocketError.wrongOwner(path)
    }
    guard path.withCString({ unlink($0) == 0 }) else {
      throw LocalAPISocketError.systemCallFailed(operation: "unlink", errno: errno)
    }
  }

  private nonisolated static func unlinkIfOwned(path: String, identity: BoundIdentity) {
    var current = stat()
    guard path.withCString({ lstat($0, &current) == 0 }) else { return }
    guard (current.st_mode & S_IFMT) == S_IFSOCK else { return }
    guard current.st_dev == identity.device, current.st_ino == identity.inode else { return }
    _ = path.withCString { unlink($0) }
  }

  // MARK: - Dispatch Sources

  private nonisolated static func makeAcceptSource(
    listenFD: Int32,
    queue: DispatchQueue,
    group: DispatchGroup,
    registry: LockedBox<ServerState>,
    handler: @escaping @MainActor @Sendable (LocalAPIRequest) -> LocalAPIResponse
  ) -> any DispatchSourceRead {
    let source = DispatchSource.makeReadSource(fileDescriptor: listenFD, queue: queue)
    source.setEventHandler {
      drainAccepts(
        listenFD: listenFD,
        queue: queue,
        group: group,
        registry: registry,
        handler: handler
      )
    }
    source.setCancelHandler {
      close(listenFD)
      group.leave()
    }
    return source
  }

  private nonisolated static func drainAccepts(
    listenFD: Int32,
    queue: DispatchQueue,
    group: DispatchGroup,
    registry: LockedBox<ServerState>,
    handler: @escaping @MainActor @Sendable (LocalAPIRequest) -> LocalAPIResponse
  ) {
    while true {
      let clientFD = accept(listenFD, nil, nil)
      if clientFD < 0 {
        if errno == EINTR { continue }
        if errno == EAGAIN || errno == EWOULDBLOCK { return }
        return
      }

      do {
        try configureCloseOnExec(clientFD)
        try configureNonBlocking(clientFD)
        configureNoSigPipe(clientFD)
        guard isSameUIDPeer(clientFD) else {
          close(clientFD)
          continue
        }
      } catch {
        close(clientFD)
        continue
      }

      let id = UUID()
      let io = LockedBox<ClientIOState>(ClientIOState(fd: clientFD, openFDSourceCount: 1))

      // Admission happens before any descriptor source exists. A `DispatchSource` that is created
      // and then released without `resume()` traps in libdispatch ("Release of an inactive
      // object"), so a refused client must never own one.
      let admitted = registry.withLock { state -> Bool in
        if state.isStopped || state.clients.count >= maxConcurrentClients {
          return false
        }
        // Counted while the lock is held so `stop()` cannot observe the client without waiting
        // for it, and cannot miss a client that was admitted just before it.
        group.enter()
        group.enter()
        state.clients[id] = ClientEntry(
          cancel: {
            io.withLock { $0.cancelAll?() }
          },
          resume: {
            io.withLock { $0.resumeAll?() }
          })
        return true
      }

      guard admitted else {
        let isBusy = registry.withLock { !$0.isStopped }
        if isBusy, let busyLine = try? LocalAPIResponse.error("Server busy.").encodeLine() {
          _ = sendBestEffort(fd: clientFD, data: busyLine)
        }
        close(clientFD)
        continue
      }

      let readSource = DispatchSource.makeReadSource(fileDescriptor: clientFD, queue: queue)
      let timeoutSource = DispatchSource.makeTimerSource(queue: queue)

      let closeClient: @Sendable () -> Void = {
        let shouldCancel = io.withLock { state -> (@Sendable () -> Void)? in
          guard !state.isClosing else { return nil }
          state.isClosing = true
          return state.writeCancel
        }
        registry.withLock { state in
          _ = state.clients.removeValue(forKey: id)
        }
        timeoutSource.cancel()
        shouldCancel?()
        readSource.cancel()
      }

      io.withLock { state in
        state.cancelAll = closeClient
        state.resumeAll = {
          readSource.resume()
          timeoutSource.resume()
        }
      }

      // A `stop()` that landed between admission and this point already ran `resume()` and
      // `cancel()`, both of which found the slots empty. Finish the teardown here instead of
      // leaving two suspended sources for libdispatch to trap on.
      let closedDuringSetup = io.withLock { $0.isClosing }
      if closedDuringSetup {
        readSource.resume()
        timeoutSource.resume()
        readSource.cancel()
        timeoutSource.cancel()
        continue
      }

      // Handlers first, then `resume()`: a source that fires before its handlers are installed
      // would otherwise lose the first readable event.
      readSource.setEventHandler {
        readFromClient(
          id: id,
          io: io,
          queue: queue,
          group: group,
          registry: registry,
          handler: handler,
          closeClient: closeClient
        )
      }
      readSource.setCancelHandler {
        let shouldClose = io.withLock { state -> Bool in
          state.openFDSourceCount -= 1
          return state.openFDSourceCount == 0
        }
        if shouldClose {
          close(clientFD)
        }
        group.leave()
      }

      timeoutSource.schedule(deadline: .now() + .seconds(clientDeadlineSeconds))
      timeoutSource.setEventHandler {
        closeClient()
      }
      timeoutSource.setCancelHandler {
        group.leave()
      }

      readSource.resume()
      timeoutSource.resume()
      io.withLock { $0.resumeAll = nil }
    }
  }

  private nonisolated static func readFromClient(
    id: UUID,
    io: LockedBox<ClientIOState>,
    queue: DispatchQueue,
    group: DispatchGroup,
    registry: LockedBox<ServerState>,
    handler: @escaping @MainActor @Sendable (LocalAPIRequest) -> LocalAPIResponse,
    closeClient: @escaping @Sendable () -> Void
  ) {
    let fd = io.withLock { $0.fd }
    var scratch = [UInt8](repeating: 0, count: readChunkSize)

    while true {
      let count = scratch.withUnsafeMutableBytes { rawBuffer -> Int in
        guard let base = rawBuffer.baseAddress else { return -1 }
        return recv(fd, base, rawBuffer.count, 0)
      }

      if count > 0 {
        enum Action {
          case continueReading
          case respond(LocalAPIResponse)
          case dispatch(LocalAPIRequest)
          case ignore
        }

        let action = io.withLock { state -> Action in
          guard !state.isClosing, !state.requestFinished else { return .ignore }
          state.readBuffer.append(contentsOf: scratch[0..<count])

          if let newlineIndex = state.readBuffer.firstIndex(of: 0x0A) {
            let lineLength = state.readBuffer.distance(
              from: state.readBuffer.startIndex, to: newlineIndex)
            let frameData = Data(state.readBuffer.prefix(through: newlineIndex))
            state.requestFinished = true
            state.readBuffer.removeAll(keepingCapacity: false)

            if lineLength > LocalAPIProtocol.maxLineBytes {
              return .respond(
                .error(
                  "Request line exceeds \(LocalAPIProtocol.maxLineBytes)-byte limit."
                )
              )
            }
            do {
              let request = try LocalAPIRequest.decodeLine(frameData)
              return .dispatch(request)
            } catch {
              return .respond(.error(error.localizedDescription))
            }
          }

          if state.readBuffer.count > LocalAPIProtocol.maxLineBytes {
            state.requestFinished = true
            state.readBuffer.removeAll(keepingCapacity: false)
            return .respond(
              .error(
                "Request line exceeds \(LocalAPIProtocol.maxLineBytes)-byte limit."
              )
            )
          }

          return .continueReading
        }

        switch action {
        case .continueReading:
          continue
        case .ignore:
          return
        case .respond(let response):
          sendResponse(
            response,
            id: id,
            io: io,
            queue: queue,
            group: group,
            registry: registry,
            closeClient: closeClient
          )
          return
        case .dispatch(let request):
          Task { @MainActor in
            let response = handler(request)
            queue.async {
              sendResponse(
                response,
                id: id,
                io: io,
                queue: queue,
                group: group,
                registry: registry,
                closeClient: closeClient
              )
            }
          }
          return
        }
      }

      if count == 0 {
        let maybeResponse = io.withLock { state -> LocalAPIResponse? in
          guard !state.isClosing else { return nil }
          if state.requestFinished {
            return nil
          }
          state.requestFinished = true
          if state.readBuffer.isEmpty {
            return nil
          }
          let lineData = state.readBuffer
          state.readBuffer.removeAll(keepingCapacity: false)
          if lineData.count > LocalAPIProtocol.maxLineBytes {
            return .error("Request line exceeds \(LocalAPIProtocol.maxLineBytes)-byte limit.")
          }
          return .error("Request must end with a newline.")
        }
        if let maybeResponse {
          sendResponse(
            maybeResponse,
            id: id,
            io: io,
            queue: queue,
            group: group,
            registry: registry,
            closeClient: closeClient
          )
        } else {
          let awaitingDispatch = io.withLock { state in
            state.requestFinished && !state.isClosing
          }
          if !awaitingDispatch {
            closeClient()
          }
        }
        return
      }

      if errno == EINTR { continue }
      if errno == EAGAIN || errno == EWOULDBLOCK { return }
      closeClient()
      return
    }
  }

  private nonisolated static func sendResponse(
    _ response: LocalAPIResponse,
    id: UUID,
    io: LockedBox<ClientIOState>,
    queue: DispatchQueue,
    group: DispatchGroup,
    registry: LockedBox<ServerState>,
    closeClient: @escaping @Sendable () -> Void
  ) {
    let encoded: Data
    do {
      encoded = try response.encodeLine()
    } catch {
      encoded =
        (try? LocalAPIResponse.error("Response encoding failed.").encodeLine())
        ?? Data("{\"status\":\"error\",\"message\":\"Response encoding failed.\"}\n".utf8)
    }

    let isActive = registry.withLock { !$0.isStopped && $0.clients[id] != nil }
    guard isActive else {
      closeClient()
      return
    }

    let fd = io.withLock { state -> Int32? in
      guard !state.isClosing else { return nil }
      state.writeBuffer = encoded
      state.writeOffset = 0
      return state.fd
    }
    guard let fd else {
      closeClient()
      return
    }

    let result = flushWriteBuffer(fd: fd, io: io)
    switch result {
    case .done:
      _ = shutdown(fd, Int32(SHUT_WR))
      closeClient()
    case .failed:
      closeClient()
    case .wouldBlock:
      let attached = registry.withLock { state -> Bool in
        guard !state.isStopped, state.clients[id] != nil else { return false }
        let added = io.withLock { ioState -> Bool in
          guard !ioState.isClosing else { return false }
          let writeSource = DispatchSource.makeWriteSource(fileDescriptor: fd, queue: queue)
          ioState.openFDSourceCount += 1
          ioState.writeCancel = { writeSource.cancel() }
          writeSource.setEventHandler {
            let status = flushWriteBuffer(fd: fd, io: io)
            switch status {
            case .wouldBlock:
              break
            case .done:
              _ = shutdown(fd, Int32(SHUT_WR))
              closeClient()
            case .failed:
              closeClient()
            }
          }
          writeSource.setCancelHandler {
            let shouldClose = io.withLock { state -> Bool in
              state.writeCancel = nil
              state.openFDSourceCount -= 1
              return state.openFDSourceCount == 0
            }
            if shouldClose {
              close(fd)
            }
            group.leave()
          }
          group.enter()
          writeSource.resume()
          return true
        }
        return added
      }

      if !attached {
        closeClient()
      }
    }
  }

  private enum FlushResult {
    case done
    case wouldBlock
    case failed
  }

  private nonisolated static func flushWriteBuffer(fd: Int32, io: LockedBox<ClientIOState>)
    -> FlushResult
  {
    while true {
      let chunk = io.withLock { state -> (Data, Int)? in
        guard !state.isClosing else { return nil }
        guard state.writeOffset < state.writeBuffer.count else { return nil }
        return (state.writeBuffer, state.writeOffset)
      }
      guard let (buffer, offset) = chunk else {
        return .done
      }

      let remaining = buffer.count - offset
      let sent = buffer.withUnsafeBytes { rawBuffer -> Int in
        guard let base = rawBuffer.baseAddress else { return -1 }
        return sendBytes(fd: fd, pointer: base.advanced(by: offset), count: remaining)
      }

      if sent > 0 {
        let isDone = io.withLock { state -> Bool in
          state.writeOffset += sent
          return state.writeOffset >= state.writeBuffer.count
        }
        if isDone { return .done }
        continue
      }

      if sent < 0 {
        if errno == EINTR { continue }
        if errno == EAGAIN || errno == EWOULDBLOCK { return .wouldBlock }
      }
      return .failed
    }
  }

  private nonisolated static func sendBestEffort(fd: Int32, data: Data) -> Bool {
    let sent = data.withUnsafeBytes { rawBuffer -> Int in
      guard let base = rawBuffer.baseAddress else { return -1 }
      return sendBytes(fd: fd, pointer: base, count: rawBuffer.count)
    }
    return sent == data.count
  }
}

/// Same-UID `AF_UNIX` NDJSON client used by `notchctl` and loopback tests.
public enum LocalAPISocketClient {
  private static let ioTimeoutSeconds = 5
  private static let readChunkSize = 4_096

  /// Sends one NDJSON request line to `path`, verifying socket type, owner, mode, and peer UID.
  public static func send(
    _ request: LocalAPIRequest,
    to path: String
  ) throws -> LocalAPIResponse {
    try LocalAPISocketPath.validate(path)
    let encoded = try request.encodeLine()

    var info = stat()
    guard path.withCString({ lstat($0, &info) == 0 }) else {
      if errno == ENOENT {
        throw LocalAPISocketError.socketNotFound(path)
      }
      throw LocalAPISocketError.systemCallFailed(operation: "lstat", errno: errno)
    }

    let fileType = info.st_mode & S_IFMT
    if fileType == S_IFLNK {
      throw LocalAPISocketError.symlinkRefused(path)
    }
    guard fileType == S_IFSOCK else {
      throw LocalAPISocketError.notASocket(path)
    }
    guard info.st_uid == getuid() else {
      throw LocalAPISocketError.wrongOwner(path)
    }
    guard (info.st_mode & 0o077) == 0 else {
      throw LocalAPISocketError.insecurePermissions(path)
    }

    let fd = try createStreamSocket()
    defer { close(fd) }

    try configureCloseOnExec(fd)
    configureNoSigPipe(fd)
    configureTimeouts(fd, seconds: ioTimeoutSeconds)

    var address = try LocalAPISocketPath.makeSockAddrUn(path: path)
    let connectResult = withUnsafePointer(to: &address) { ptr in
      ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
        connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    guard connectResult == 0 else {
      throw LocalAPISocketError.systemCallFailed(operation: "connect", errno: errno)
    }

    guard isSameUIDPeer(fd) else {
      throw LocalAPISocketError.peerUIDMismatch
    }

    try writeAll(fd: fd, data: encoded)
    let responseLine = try readLine(fd: fd)
    return try LocalAPIResponse.decodeLine(responseLine)
  }

  private static func writeAll(fd: Int32, data: Data) throws {
    var offset = 0
    try data.withUnsafeBytes { rawBuffer in
      guard let base = rawBuffer.baseAddress else { return }
      while offset < rawBuffer.count {
        let written = sendBytes(
          fd: fd,
          pointer: base.advanced(by: offset),
          count: rawBuffer.count - offset
        )
        if written > 0 {
          offset += written
        } else if written < 0 && errno == EINTR {
          continue
        } else {
          throw LocalAPISocketError.systemCallFailed(operation: "send", errno: errno)
        }
      }
    }
  }

  private static func readLine(fd: Int32) throws -> Data {
    var buffer = Data()
    var scratch = [UInt8](repeating: 0, count: readChunkSize)

    while true {
      let count = scratch.withUnsafeMutableBytes { rawBuffer -> Int in
        guard let base = rawBuffer.baseAddress else { return -1 }
        return recv(fd, base, rawBuffer.count, 0)
      }

      if count > 0 {
        buffer.append(contentsOf: scratch[0..<count])
        if let newlineIndex = buffer.firstIndex(of: 0x0A) {
          let lineLength = buffer.distance(from: buffer.startIndex, to: newlineIndex)
          guard lineLength <= LocalAPIProtocol.maxLineBytes else {
            throw LocalAPISocketError.responseTooLarge
          }
          return Data(buffer.prefix(through: newlineIndex))
        }
        if buffer.count > LocalAPIProtocol.maxLineBytes {
          throw LocalAPISocketError.responseTooLarge
        }
      } else if count == 0 {
        throw LocalAPISocketError.unexpectedEOF
      } else if errno == EINTR {
        continue
      } else {
        throw LocalAPISocketError.systemCallFailed(operation: "recv", errno: errno)
      }
    }
  }
}

// MARK: - Platform POSIX Helpers

private func createStreamSocket() throws -> Int32 {
  #if canImport(Darwin)
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
  #else
    let fd = socket(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0)
  #endif
  guard fd >= 0 else {
    throw LocalAPISocketError.systemCallFailed(operation: "socket", errno: errno)
  }
  return fd
}

private func configureCloseOnExec(_ fd: Int32) throws {
  let flags = fcntl(fd, F_GETFD, 0)
  guard flags >= 0, fcntl(fd, F_SETFD, flags | FD_CLOEXEC) == 0 else {
    throw LocalAPISocketError.systemCallFailed(operation: "fcntl(FD_CLOEXEC)", errno: errno)
  }
}

private func configureNonBlocking(_ fd: Int32) throws {
  let flags = fcntl(fd, F_GETFL, 0)
  guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else {
    throw LocalAPISocketError.systemCallFailed(operation: "fcntl(O_NONBLOCK)", errno: errno)
  }
}

private func configureNoSigPipe(_ fd: Int32) {
  #if canImport(Darwin)
    var one: Int32 = 1
    _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
  #endif
}

private func configureTimeouts(_ fd: Int32, seconds: Int) {
  var tv = timeval(tv_sec: seconds, tv_usec: 0)
  let size = socklen_t(MemoryLayout<timeval>.size)
  _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, size)
  _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, size)
}

private func sendBytes(fd: Int32, pointer: UnsafeRawPointer, count: Int) -> Int {
  #if canImport(Darwin)
    return send(fd, pointer, count, 0)
  #else
    return send(fd, pointer, count, Int32(MSG_NOSIGNAL))
  #endif
}

private func isSameUIDPeer(_ fd: Int32) -> Bool {
  #if canImport(Darwin)
    var peerUID: uid_t = 0
    var peerGID: gid_t = 0
    guard getpeereid(fd, &peerUID, &peerGID) == 0 else { return false }
    return peerUID == getuid()
  #else
    // Same layout as glibc's `struct ucred`, which Swift's Glibc module does not export.
    struct PeerCredentials {
      var pid: pid_t = 0
      var uid: uid_t = 0
      var gid: gid_t = 0
    }
    var cred = PeerCredentials()
    var length = socklen_t(MemoryLayout<PeerCredentials>.size)
    let result = getsockopt(fd, SOL_SOCKET, SO_PEERCRED, &cred, &length)
    guard result == 0, length == socklen_t(MemoryLayout<PeerCredentials>.size) else {
      return false
    }
    return cred.uid == getuid()
  #endif
}

extension String {
  fileprivate func trimmingTrailingSlashesIfNeeded() -> String {
    guard count > 1 else { return self }
    var result = self
    while result.count > 1, result.hasSuffix("/") {
      result.removeLast()
    }
    return result
  }
}
