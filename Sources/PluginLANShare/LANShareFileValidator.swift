import Foundation
import Synchronization

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif

public enum LANShareFileError: Error, Equatable, Sendable {
  case notAFileURL
  case emptyPath
  case containsNul
  case notFound
  case symlinkRefused
  case notRegularFile
  case permissionDenied
  case invalidFileSize
  case statFailed(Int32)
  case openFailed(Int32)
  case readFailed(Int32)
  case truncated
  case closed
}

/// Pinned POSIX file descriptor opened with `O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK`.
///
/// Never holds the lock across blocking `pread` calls: tracks in-flight readers so `close()` is
/// non-blocking for callers while guaranteeing the descriptor is never closed out from under an
/// active reader (eliminating fd-reuse races).
public final class LANShareFileHandle: Sendable {
  private struct State: Sendable {
    var fd: Int32?
    var inFlightReads: Int = 0
    var isClosing = false
  }

  public let displayName: String
  public let byteCount: Int64
  private let state: Mutex<State>

  public init(fd: Int32, displayName: String, byteCount: Int64) {
    self.displayName = displayName
    self.byteCount = byteCount
    self.state = Mutex(State(fd: fd))
  }

  deinit {
    close()
  }

  public var isClosed: Bool {
    state.withLock { $0.isClosing || $0.fd == nil }
  }

  /// Requests descriptor closure. Closes immediately if no `pread` is active; otherwise the last
  /// finishing reader closes the descriptor.
  public func close() {
    let fdToClose: Int32? = state.withLock { state in
      state.isClosing = true
      guard state.inFlightReads == 0, let fd = state.fd else {
        return nil
      }
      state.fd = nil
      return fd
    }
    if let fdToClose {
      Self.posixClose(fdToClose)
    }
  }

  /// Reads up to `maxBytes` starting at `offset` using `pread`.
  ///
  /// Handles `EINTR` and short reads cleanly. Returns an empty `Data` only when `offset >= byteCount`;
  /// throws `.truncated` if the file shrank below the pinned `byteCount`.
  public func readChunk(at offset: Int64, maxBytes: Int = LANShareHTTPConstants.chunkSizeBytes)
    throws -> Data
  {
    guard offset >= 0, maxBytes > 0 else {
      return Data()
    }
    guard offset < byteCount else {
      return Data()
    }

    let acquiredFD: Int32 = try state.withLock { state in
      guard !state.isClosing, let fd = state.fd else {
        throw LANShareFileError.closed
      }
      state.inFlightReads += 1
      return fd
    }

    defer {
      let fdToClose: Int32? = state.withLock { state in
        state.inFlightReads -= 1
        guard state.isClosing, state.inFlightReads == 0, let fd = state.fd else {
          return nil
        }
        state.fd = nil
        return fd
      }
      if let fdToClose {
        Self.posixClose(fdToClose)
      }
    }

    let remainingInFile = byteCount - offset
    let targetCount = Int(min(Int64(maxBytes), remainingInFile))
    var buffer = Data(count: targetCount)
    var totalRead = 0

    try buffer.withUnsafeMutableBytes { rawBuffer in
      guard let base = rawBuffer.baseAddress else {
        throw LANShareFileError.readFailed(EINVAL)
      }
      while totalRead < targetCount {
        let result = pread(
          acquiredFD,
          base.advanced(by: totalRead),
          targetCount - totalRead,
          off_t(offset + Int64(totalRead))
        )
        if result < 0 {
          if errno == EINTR { continue }
          throw LANShareFileError.readFailed(errno)
        }
        if result == 0 {
          throw LANShareFileError.truncated
        }
        totalRead += result
      }
    }

    if totalRead < targetCount {
      buffer.count = totalRead
    }
    return buffer
  }

  private static func posixClose(_ fd: Int32) {
    #if canImport(Darwin)
      _ = Darwin.close(fd)
    #elseif canImport(Glibc)
      _ = Glibc.close(fd)
    #endif
  }
}

public protocol LANShareFileOpener: Sendable {
  func openPinnedRegularFile(at url: URL) throws -> LANShareFileHandle
}

/// Strict POSIX file validator that pins a single regular file without following symlinks.
public struct SystemLANShareFileOpener: LANShareFileOpener {
  public init() {}

  public func openPinnedRegularFile(at url: URL) throws -> LANShareFileHandle {
    guard url.isFileURL else {
      throw LANShareFileError.notAFileURL
    }
    let path = url.path(percentEncoded: false)
    guard !path.isEmpty else {
      throw LANShareFileError.emptyPath
    }
    guard !path.utf8.contains(0) else {
      throw LANShareFileError.containsNul
    }

    var linkInfo = stat()
    guard lstat(path, &linkInfo) == 0 else {
      throw mapStatOrOpenError(errno)
    }

    let linkType = linkInfo.st_mode & S_IFMT
    if linkType == S_IFLNK {
      throw LANShareFileError.symlinkRefused
    }
    guard linkType == S_IFREG else {
      throw LANShareFileError.notRegularFile
    }

    // O_NOFOLLOW closes symlink swap races; O_NONBLOCK ensures FIFOs cannot block if swapped.
    let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
    guard fd >= 0 else {
      throw mapStatOrOpenError(errno)
    }

    var fdInfo = stat()
    guard fstat(fd, &fdInfo) == 0 else {
      let code = errno
      closeFD(fd)
      throw LANShareFileError.statFailed(code)
    }

    let fdType = fdInfo.st_mode & S_IFMT
    guard fdType == S_IFREG else {
      closeFD(fd)
      throw fdType == S_IFLNK ? LANShareFileError.symlinkRefused : LANShareFileError.notRegularFile
    }

    guard fdInfo.st_size >= 0 else {
      closeFD(fd)
      throw LANShareFileError.invalidFileSize
    }

    let displayName =
      url.lastPathComponent.isEmpty
      ? LANShareHeaderSanitizer.fallbackFilename
      : url.lastPathComponent
    return LANShareFileHandle(
      fd: fd,
      displayName: displayName,
      byteCount: Int64(fdInfo.st_size)
    )
  }

  private func mapStatOrOpenError(_ code: Int32) -> LANShareFileError {
    switch code {
    case ENOENT, ENOTDIR:
      return .notFound
    case ELOOP:
      return .symlinkRefused
    case EACCES, EPERM:
      return .permissionDenied
    default:
      return .openFailed(code)
    }
  }

  private func closeFD(_ fd: Int32) {
    #if canImport(Darwin)
      _ = Darwin.close(fd)
    #elseif canImport(Glibc)
      _ = Glibc.close(fd)
    #endif
  }
}
