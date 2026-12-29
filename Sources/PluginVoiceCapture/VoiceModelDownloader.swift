import Foundation

/// Per-model lifecycle state surfaced by `VoiceModelManager`.
public enum VoiceModelState: Equatable, Sendable {
  case idle
  case downloading(progress: Double, bytesReceived: Int64)
  case verifying
  case installed
  case failed(String)
}

/// Errors emitted by model download, verification, selection, or deletion.
public enum VoiceModelError: Error, Equatable, Sendable {
  case unavailable
  case invalidFileName
  case invalidDirectory
  case invalidURL
  case redirectRejected(String)
  case httpStatus(Int)
  case sizeMismatch(expected: Int64, actual: Int64)
  case checksumMismatch
  case symlinkRejected
  case notRegularFile
  case writableByOthers
  case pathOutsideModelsDirectory
  case notInstalled
  case fileIO(String)
  case network(String)
  case cancelled

  public var userMessage: String {
    switch self {
    case .unavailable:
      L10n.string("Model downloads are unavailable on this platform.")
    case .invalidFileName:
      L10n.string("Invalid model file name.")
    case .invalidDirectory:
      L10n.string("Models folder must be a real directory, not a symbolic link.")
    case .invalidURL:
      L10n.string("Model download URL was rejected.")
    case .redirectRejected(let host):
      L10n.format("Blocked redirect to untrusted host (%@).", host)
    case .httpStatus(let code):
      L10n.format("Download failed with HTTP status %lld.", code)
    case .sizeMismatch(let expected, let actual):
      L10n.format(
        "Downloaded file size mismatch (expected %lld bytes, got %lld bytes).", expected, actual)
    case .checksumMismatch:
      L10n.string("SHA-256 verification failed. The downloaded file was deleted.")
    case .symlinkRejected:
      L10n.string("Refused symbolic link inside the models folder.")
    case .notRegularFile:
      L10n.string("Refused non-regular file inside the models folder.")
    case .writableByOthers:
      L10n.string("Model file must not be group- or world-writable.")
    case .pathOutsideModelsDirectory:
      L10n.string("Refused path outside the models folder.")
    case .notInstalled:
      L10n.string("Model is not installed.")
    case .fileIO(let reason):
      L10n.format("File error: %@", reason)
    case .network(let reason):
      L10n.format("Network error: %@", reason)
    case .cancelled:
      L10n.string("Download cancelled.")
    }
  }
}

/// Streaming downloader contract implemented by `URLSessionVoiceModelDownloader` on macOS and fakes
/// in unit tests.
///
/// Implementations write strictly to `destinationPartURL` and enforce `model.exactBytes` as a hard
/// byte cap. `VoiceModelManager` owns final SHA-256 verification, `0600` permissions, and atomic
/// installation.
public protocol VoiceModelDownloader: Sendable {
  func download(
    _ model: VoiceModelSpec,
    to destinationPartURL: URL,
    onProgress: @escaping @Sendable (_ bytesReceived: Int64) -> Void
  ) async throws

  /// Synchronously aborts any active transfer for `modelID`.
  func cancel(modelID: String)
}

/// Default downloader for Linux builds and standalone tests; never touches the network.
public struct NoOpVoiceModelDownloader: VoiceModelDownloader, Sendable {
  public init() {}

  public func download(
    _ model: VoiceModelSpec,
    to destinationPartURL: URL,
    onProgress: @escaping @Sendable (_ bytesReceived: Int64) -> Void
  ) async throws {
    throw VoiceModelError.unavailable
  }

  public func cancel(modelID: String) {}
}
