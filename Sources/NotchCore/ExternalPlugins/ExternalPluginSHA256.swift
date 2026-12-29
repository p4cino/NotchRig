import Foundation
import NotchSHA256

/// Computes lowercase hexadecimal SHA-256 digests using the shared `NotchSHA256` module.
enum ExternalPluginSHA256 {
  typealias DigestError = NotchSHA256Error

  /// Upper bound on external plugin executable size hashed in-process (128 MiB).
  static let maxFileBytes: Int64 = 128 * 1024 * 1024

  static func hexDigest(of data: Data) -> String {
    NotchSHA256.hexDigest(data)
  }

  static func hexDigest(ofFileAt url: URL) throws -> String {
    try NotchSHA256.fileHexDigest(at: url, maxBytes: maxFileBytes)
  }

  /// Computes SHA-256 directly from an already-open POSIX file descriptor (reading from offset 0
  /// without taking ownership of closing `fd`).
  static func hexDigest(ofFileDescriptor fd: Int32) throws -> String {
    try NotchSHA256.fileHexDigest(fileDescriptor: fd, maxBytes: maxFileBytes).hex
  }
}
