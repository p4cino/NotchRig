import Foundation

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif

/// Validated, in-memory regular file payload ready for upload.
public struct CloudUploadFilePayload: Sendable {
  public let fileName: String
  public let fileExtension: String
  public let mimeType: String
  public let data: Data
  public let sizeBytes: Int

  public init(fileName: String, fileExtension: String, mimeType: String, data: Data) {
    self.fileName = fileName
    self.fileExtension = fileExtension
    self.mimeType = mimeType
    self.data = data
    self.sizeBytes = data.count
  }
}

/// Abstracts secure regular-file reading so upload logic and security checks are easily testable.
public protocol CloudUploadFileReading: Sendable {
  func readRegularFile(at url: URL, maxBytes: Int) async throws -> CloudUploadFilePayload
}

/// POSIX regular-file reader that enforces:
/// - `lstat` check rejecting symlinks and non-regular files (FIFOs, sockets, devices, directories).
/// - Atomic `open(O_RDONLY | O_NOFOLLOW | O_CLOEXEC)` preventing TOCTOU symlink swaps.
/// - `fstat` verification matching `st_dev`/`st_ino` from `lstat`, `S_ISREG`, and `<= maxBytes`.
/// - Chunked 1 MiB reads handling `EINTR`/short reads, cooperative cancellation, and `maxBytes + 1`
///   cap so growing files cannot bypass the 100 MiB limit.
/// - Executed off `@MainActor`.
public struct POSIXCloudUploadFileReader: CloudUploadFileReading {
  private static let chunkSize = 1024 * 1024

  public init() {}

  public func readRegularFile(at url: URL, maxBytes: Int) async throws -> CloudUploadFilePayload {
    guard url.isFileURL else { throw CloudUploadError.notRegularFile }
    let ext = url.pathExtension.lowercased()
    guard CloudUploadConstants.supportedFileExtensions.contains(ext) else {
      throw CloudUploadError.unsupportedFileType
    }
    let cleanName = try CloudUploadHeaderEncoder.sanitizedFileName(url.lastPathComponent)
    let path = url.path

    // Run blocking POSIX I/O off the cooperative main actor while propagating cancellation.
    let readTask = Task.detached(priority: .userInitiated) {
      try Self.readBlocking(
        path: path,
        fileName: cleanName,
        fileExtension: ext,
        maxBytes: maxBytes
      )
    }
    return try await withTaskCancellationHandler {
      try await readTask.value
    } onCancel: {
      readTask.cancel()
    }
  }

  private static func readBlocking(
    path: String,
    fileName: String,
    fileExtension: String,
    maxBytes: Int
  ) throws -> CloudUploadFilePayload {
    var lstatInfo = stat()
    guard lstat(path, &lstatInfo) == 0 else {
      throw CloudUploadError.fileUnreadable
    }
    if (lstatInfo.st_mode & S_IFMT) == S_IFLNK {
      throw CloudUploadError.symlinkRefused
    }
    guard (lstatInfo.st_mode & S_IFMT) == S_IFREG else {
      throw CloudUploadError.notRegularFile
    }
    if lstatInfo.st_size < 0 || lstatInfo.st_size > Int64(maxBytes) {
      throw CloudUploadError.fileTooLarge
    }

    let flags = O_RDONLY | O_NOFOLLOW | O_CLOEXEC
    let fd = open(path, flags)
    if fd < 0 {
      if errno == ELOOP {
        throw CloudUploadError.symlinkRefused
      }
      throw CloudUploadError.fileUnreadable
    }
    defer { close(fd) }

    var fstatInfo = stat()
    guard fstat(fd, &fstatInfo) == 0 else {
      throw CloudUploadError.fileUnreadable
    }
    // Reject TOCTOU swaps between lstat and open.
    guard fstatInfo.st_dev == lstatInfo.st_dev, fstatInfo.st_ino == lstatInfo.st_ino else {
      throw CloudUploadError.fileUnreadable
    }
    guard (fstatInfo.st_mode & S_IFMT) == S_IFREG else {
      throw CloudUploadError.notRegularFile
    }
    if fstatInfo.st_size < 0 || fstatInfo.st_size > Int64(maxBytes) {
      throw CloudUploadError.fileTooLarge
    }

    var data = Data()
    data.reserveCapacity(Int(fstatInfo.st_size))
    var buffer = [UInt8](repeating: 0, count: chunkSize)

    while true {
      try Task.checkCancellation()
      let bytesRead = buffer.withUnsafeMutableBytes { rawBuffer -> Int in
        guard let base = rawBuffer.baseAddress else { return -1 }
        return read(fd, base, rawBuffer.count)
      }
      if bytesRead > 0 {
        if data.count + bytesRead > maxBytes {
          throw CloudUploadError.fileTooLarge
        }
        data.append(buffer, count: bytesRead)
      } else if bytesRead == 0 {
        break
      } else if errno == EINTR {
        continue
      } else {
        throw CloudUploadError.fileUnreadable
      }
    }

    return CloudUploadFilePayload(
      fileName: fileName,
      fileExtension: fileExtension,
      mimeType: CloudUploadConstants.mimeType(forExtension: fileExtension),
      data: data
    )
  }
}
