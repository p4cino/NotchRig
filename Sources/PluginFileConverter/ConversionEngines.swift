import Foundation
import NotchPluginSDK

/// Offline image conversion backend (`ImageIO` / `CoreImage` on macOS).
public protocol ImageConversionEngine: Sendable {
  /// Image output formats whose native encoders are available on this host.
  var supportedOutputFormats: Set<ConverterOutputFormat> { get }

  /// Converts a validated image (or first frame of a GIF) at `input` to `format` at `output`.
  func convert(input: URL, to format: ConverterOutputFormat, output: URL) async throws
}

/// Offline video/audio conversion backend (`AVFoundation` + optional local `ffmpeg` on macOS).
public protocol MediaConversionEngine: Sendable {
  /// Validates whether `path` resolves to an executable local `ffmpeg` binary.
  func validateFFmpegPath(_ path: String?) -> Result<String, ConversionError>

  /// Converts `input` to `format` at `output`. `ffmpegPath` is optional and user-configured.
  func convert(
    input: URL,
    to format: ConverterOutputFormat,
    output: URL,
    ffmpegPath: String?
  ) async throws

  /// Synchronously cancels any active exports and kills any running `ffmpeg` process group.
  func cancelAll()
}

/// Offline document conversion backend (`PDFKit` / `CoreText` on macOS).
public protocol DocumentConversionEngine: Sendable {
  /// Converts `input` (`pdf`, `txt`, `md`, `rtf`) to `format` (`pdf` or `txt`) at `output`.
  func convert(
    input: URL,
    to format: ConverterOutputFormat,
    output: URL,
    workspace: any OutputWorkspace
  ) async throws
}

/// Manages the converter's private `0700` per-session output directory and safe file access.
public protocol OutputWorkspace: Sendable {
  /// Maximum accepted document byte size (protection against huge inputs and PDF text bombs).
  static var maximumDocumentBytes: Int { get }

  /// Validates that `url` exists, is a regular file (not a symlink/directory/FIFO), and returns its size.
  func validateRegularInput(_ url: URL) throws -> Int64

  /// Allocates a unique non-colliding output URL inside the private `0700` session directory.
  /// Lazily creates the directory on first use; throws `ConversionError.workspaceClosed` after `cleanup()`.
  func allocateOutputURL(for inputName: String, target: ConverterOutputFormat) throws -> URL

  /// Reads up to `maxBytes` from a regular non-symlink input file (`O_RDONLY | O_NOFOLLOW` + `fstat`).
  func readRegularFileData(at url: URL, maxBytes: Int) throws -> Data

  /// Atomically creates a new output file (`O_CREAT | O_EXCL | O_NOFOLLOW`, mode `0600`) inside the session dir.
  func writeNewOutputFile(_ data: Data, to outputURL: URL) throws

  /// Returns `true` iff `url` is a regular non-symlink file strictly inside the active session dir.
  func isValidOutput(_ url: URL) -> Bool

  /// Returns the byte count of an existing regular output file inside the session dir, or `nil`.
  func outputByteCount(for url: URL) -> Int64?

  /// Removes a single output file safely (only if strictly inside the session dir and not a symlink).
  func removeOutput(at url: URL)

  /// Deletes all files inside the session dir while keeping the workspace open for future conversions.
  func clearContents()

  /// Permanently closes the workspace and deletes the private session directory synchronously.
  func cleanup()
}

extension OutputWorkspace {
  public static var maximumDocumentBytes: Int { 50 * 1024 * 1024 }
}

/// Bundled dependencies injected into `FileConverterPlugin` and `FileConverterModel`.
public struct FileConverterServices: Sendable {
  public let image: any ImageConversionEngine
  public let media: any MediaConversionEngine
  public let document: any DocumentConversionEngine
  public let workspace: any OutputWorkspace
  public let clock: ConverterClock
  public let reveal: @MainActor @Sendable (URL) -> Void
  public let chooseFFmpegPath: @MainActor @Sendable () async -> String?

  public init(
    image: any ImageConversionEngine,
    media: any MediaConversionEngine,
    document: any DocumentConversionEngine,
    workspace: any OutputWorkspace,
    clock: ConverterClock = .system,
    reveal: @escaping @MainActor @Sendable (URL) -> Void,
    chooseFFmpegPath: @escaping @MainActor @Sendable () async -> String? = { nil }
  ) {
    self.image = image
    self.media = media
    self.document = document
    self.workspace = workspace
    self.clock = clock
    self.reveal = reveal
    self.chooseFFmpegPath = chooseFFmpegPath
  }
}
