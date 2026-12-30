import Foundation

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif

/// Creates private `0700` temporary directories and `0600` 16 kHz mono Int16 PCM WAV files,
/// validates external executable/model files without following symlinks, and cleans up immediately.
enum WhisperTempFileManager {
  static let sampleRate: UInt32 = 16_000
  static let channels: UInt16 = 1
  static let bitsPerSample: UInt16 = 16
  static let wavHeaderSize = 44

  enum ValidationError: Error, Equatable {
    case notFound
    case symlinkRejected
    case notRegularFile
    case writableByOthers
    case emptyFile
    case notExecutable
  }

  /// Strictly checks a file using `O_RDONLY | O_NOFOLLOW` + `fstat` (`S_ISREG`, non-empty,
  /// not group/world-writable, and optionally executable).
  static func validateRegularFile(
    path: String,
    requireExecutable: Bool
  ) throws {
    let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    if fd < 0 {
      let err = errno
      if err == ELOOP {
        throw ValidationError.symlinkRejected
      }
      throw ValidationError.notFound
    }
    defer { close(fd) }

    var info = stat()
    guard fstat(fd, &info) == 0 else {
      throw ValidationError.notFound
    }
    let fileType = info.st_mode & S_IFMT
    guard fileType == S_IFREG else {
      throw ValidationError.notRegularFile
    }
    guard info.st_size > 0 else {
      throw ValidationError.emptyFile
    }
    // Reject group- or world-writable binaries/models.
    guard (info.st_mode & 0o022) == 0 else {
      throw ValidationError.writableByOthers
    }
    if requireExecutable {
      guard (info.st_mode & 0o111) != 0, access(path, X_OK) == 0 else {
        throw ValidationError.notExecutable
      }
    }
  }

  /// Owns one `0700` temp directory and its `0600` WAV file, removing both on `cleanup()`.
  struct TempWAVHandle: Sendable {
    let directoryURL: URL
    let wavURL: URL

    func cleanup() {
      let fm = FileManager.default
      try? fm.removeItem(at: wavURL)
      try? fm.removeItem(at: directoryURL)
    }
  }

  /// Creates a fresh `0700` temp directory and opens a new `0600` WAV file with
  /// `O_CREAT | O_EXCL | O_NOFOLLOW`, writing a placeholder 44-byte RIFF/WAVE header.
  static func createTempWAV(in parentDirectory: URL = FileManager.default.temporaryDirectory)
    throws -> (handle: TempWAVHandle, fd: Int32)
  {
    let dirURL = parentDirectory.appendingPathComponent(
      "notchrig-voice-\(UUID().uuidString)", isDirectory: true)
    let dirPath = dirURL.path
    guard mkdir(dirPath, 0o700) == 0 else {
      throw VoiceCaptureError.audioEngineFailed("Could not create temporary directory.")
    }
    // Ensure exact 0700 regardless of umask.
    _ = chmod(dirPath, 0o700)

    let wavURL = dirURL.appendingPathComponent("capture.wav", isDirectory: false)
    let fd = open(wavURL.path, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard fd >= 0 else {
      try? FileManager.default.removeItem(at: dirURL)
      throw VoiceCaptureError.audioEngineFailed("Could not create temporary audio file.")
    }
    _ = fchmod(fd, 0o600)

    let header = makeWAVHeader(dataByteCount: 0)
    let wroteHeader = header.withUnsafeBytes { bytes in
      guard let base = bytes.baseAddress else { return false }
      return writeAll(fd: fd, buffer: base, count: bytes.count)
    }
    guard wroteHeader else {
      close(fd)
      let handle = TempWAVHandle(directoryURL: dirURL, wavURL: wavURL)
      handle.cleanup()
      throw VoiceCaptureError.audioEngineFailed("Could not write temporary WAV header.")
    }

    return (TempWAVHandle(directoryURL: dirURL, wavURL: wavURL), fd)
  }

  /// Patches the RIFF and `data` chunk sizes in place before closing `fd`.
  @discardableResult
  static func finalizeWAV(fd: Int32, pcmByteCount: UInt32) -> Bool {
    guard lseek(fd, 0, SEEK_SET) == 0 else { return false }
    let header = makeWAVHeader(dataByteCount: pcmByteCount)
    return header.withUnsafeBytes { bytes in
      guard let base = bytes.baseAddress else { return false }
      return writeAll(fd: fd, buffer: base, count: bytes.count)
    }
  }

  /// Builds a standard 44-byte little-endian 16 kHz mono Int16 PCM WAV header.
  static func makeWAVHeader(dataByteCount: UInt32) -> Data {
    var data = Data()
    data.reserveCapacity(wavHeaderSize)

    let byteRate = sampleRate * UInt32(channels) * UInt32(bitsPerSample / 8)
    let blockAlign = channels * (bitsPerSample / 8)
    let riffSize = UInt32(36) &+ dataByteCount

    data.append(contentsOf: Array("RIFF".utf8))
    data.appendLittleEndian(riffSize)
    data.append(contentsOf: Array("WAVE".utf8))
    data.append(contentsOf: Array("fmt ".utf8))
    data.appendLittleEndian(UInt32(16))  // PCM chunk size
    data.appendLittleEndian(UInt16(1))  // PCM format
    data.appendLittleEndian(channels)
    data.appendLittleEndian(sampleRate)
    data.appendLittleEndian(byteRate)
    data.appendLittleEndian(blockAlign)
    data.appendLittleEndian(bitsPerSample)
    data.append(contentsOf: Array("data".utf8))
    data.appendLittleEndian(dataByteCount)
    return data
  }

  static func writeAll(fd: Int32, buffer: UnsafeRawPointer, count: Int) -> Bool {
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

extension Data {
  fileprivate mutating func appendLittleEndian(_ value: UInt16) {
    var le = value.littleEndian
    Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
  }

  fileprivate mutating func appendLittleEndian(_ value: UInt32) {
    var le = value.littleEndian
    Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
  }
}
