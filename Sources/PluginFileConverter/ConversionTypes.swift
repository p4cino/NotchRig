import Foundation
import NotchPluginSDK

/// Describes errors raised during validation, planning, or offline conversion.
public enum ConversionError: Error, LocalizedError, Equatable, Sendable {
  case unsupportedInput(String)
  case unsupportedConversion(from: String, to: ConverterOutputFormat)
  case encoderUnavailable(ConverterOutputFormat)
  case ffmpegRequired(ConverterOutputFormat)
  case invalidFFmpegPath(String)
  case ffmpegFailed(exitCode: Int32, detail: String)
  case notARegularFile(String)
  case symlinkRefused(String)
  case fileTooLarge(name: String, maxBytes: Int)
  case invalidOutputPath
  case workspaceClosed
  case lockedDocument(String)
  case invalidTextEncoding(String)
  case noVideoTrack(String)
  case emptyMedia(String)
  case imageTooLarge(
    name: String, width: Int, height: Int, maximumDimension: Int, maximumPixels: Int)
  case imageSizeUnreadable(String)
  case documentTooLong(name: String, maximumPages: Int)
  case conversionFailed(String)

  public var errorDescription: String? {
    switch self {
    case .unsupportedInput(let name):
      L10n.format("“%@” is not a supported file type.", name)
    case .unsupportedConversion(let ext, let target):
      L10n.format("Cannot convert .%1$@ to %2$@.", ext, target.displayName)
    case .encoderUnavailable(let format):
      L10n.format("%@ encoding is not available on this Mac.", format.displayName)
    case .ffmpegRequired(let format):
      L10n.format(
        "%@ conversion requires configuring a local ffmpeg path in Settings.", format.displayName)
    case .invalidFFmpegPath(let reason):
      L10n.format("Invalid ffmpeg path: %@", reason)
    case .ffmpegFailed(let exitCode, let detail):
      detail.isEmpty
        ? L10n.format("ffmpeg exited with status %d.", exitCode)
        : L10n.format("ffmpeg failed (%1$d): %2$@", exitCode, detail)
    case .notARegularFile(let name):
      L10n.format("“%@” is not a regular file.", name)
    case .symlinkRefused(let name):
      L10n.format("Symbolic links are not accepted (“%@”).", name)
    case .fileTooLarge(let name, let maxBytes):
      L10n.format("“%1$@” exceeds the %2$@ limit.", name, ByteSizeFormat.string(from: maxBytes))
    case .invalidOutputPath:
      L10n.string("Refused to access a path outside the converter's private output folder.")
    case .workspaceClosed:
      L10n.string("The converter session has been closed.")
    case .lockedDocument(let name):
      L10n.format("“%@” is password-protected and cannot be extracted.", name)
    case .invalidTextEncoding(let name):
      L10n.format("“%@” could not be decoded as UTF-8 text.", name)
    case .noVideoTrack(let name):
      L10n.format("“%@” does not contain a video track.", name)
    case .emptyMedia(let name):
      L10n.format("“%@” has no playable frames or duration.", name)
    case .imageTooLarge(let name, let width, let height, let maximumDimension, let maximumPixels):
      L10n.format(
        "“%1$@” is %2$@ × %3$@ px, above the limit of %4$@ px per side and %5$@ megapixels.",
        name, String(width), String(height), String(maximumDimension),
        String(maximumPixels / 1_000_000))
    case .imageSizeUnreadable(let name):
      L10n.format("The pixel size of “%@” could not be read, so it was not opened.", name)
    case .documentTooLong(let name, let maximumPages):
      L10n.format("“%1$@” would produce more than %2$lld PDF pages.", name, maximumPages)
    case .conversionFailed(let message):
      message
    }
  }
}

/// Capabilities reported by the current host engines.
public struct ConversionCapabilities: Sendable, Equatable {
  public var availableImageOutputs: Set<ConverterOutputFormat>
  public var isFFmpegAvailable: Bool

  public init(
    availableImageOutputs: Set<ConverterOutputFormat> = [.png, .jpg, .heic, .webp],
    isFFmpegAvailable: Bool = false
  ) {
    self.availableImageOutputs = availableImageOutputs
    self.isFFmpegAvailable = isFFmpegAvailable
  }

  /// Whether `format` can currently run on this machine, returning a reason if unavailable.
  public func unavailabilityReason(for format: ConverterOutputFormat) -> String? {
    if format.requiresFFmpeg && !isFFmpegAvailable {
      return L10n.string("Requires configuring local ffmpeg in Settings")
    }
    if format.kind == .image && !availableImageOutputs.contains(format) {
      return L10n.format("%@ encoder is unavailable on this Mac", format.displayName)
    }
    return nil
  }

  public func isAvailable(_ format: ConverterOutputFormat) -> Bool {
    unavailabilityReason(for: format) == nil
  }
}

/// A validated input file staged for conversion.
public struct ConverterInputItem: Identifiable, Hashable, Sendable {
  public let id: UUID
  public let url: URL
  public let name: String
  public let fileExtension: String
  public let byteCount: Int64

  public init(
    id: UUID = UUID(),
    url: URL,
    name: String? = nil,
    fileExtension: String? = nil,
    byteCount: Int64 = 0
  ) {
    self.id = id
    self.url = url
    self.name = name ?? url.lastPathComponent
    self.fileExtension = (fileExtension ?? url.pathExtension).lowercased()
    self.byteCount = byteCount
  }
}

/// A completed output file stored in the private per-session temp directory.
public struct ConverterOutputItem: Identifiable, Hashable, Sendable {
  public let id: UUID
  public let url: URL
  public let name: String
  public let sourceName: String
  public let format: ConverterOutputFormat
  public let byteCount: Int64
  public var isMissing: Bool

  public init(
    id: UUID = UUID(),
    url: URL,
    name: String? = nil,
    sourceName: String,
    format: ConverterOutputFormat,
    byteCount: Int64,
    isMissing: Bool = false
  ) {
    self.id = id
    self.url = url
    self.name = name ?? url.lastPathComponent
    self.sourceName = sourceName
    self.format = format
    self.byteCount = byteCount
    self.isMissing = isMissing
  }
}

/// Progress snapshot for an active conversion batch.
public struct ConversionJobState: Equatable, Sendable {
  public let target: ConverterOutputFormat
  public let completedCount: Int
  public let totalCount: Int
  public let currentFileName: String

  public var progress: Double {
    guard totalCount > 0 else { return 0 }
    return min(1, max(0, Double(completedCount) / Double(totalCount)))
  }

  public init(
    target: ConverterOutputFormat,
    completedCount: Int,
    totalCount: Int,
    currentFileName: String
  ) {
    self.target = target
    self.completedCount = completedCount
    self.totalCount = totalCount
    self.currentFileName = currentFileName
  }
}

/// Persisted settings for the converter plugin.
public struct ConverterPreferences: Codable, Equatable, Sendable {
  /// Optional absolute path to a user-installed local `ffmpeg` executable.
  public var ffmpegPath: String?

  public init(ffmpegPath: String? = nil) {
    self.ffmpegPath = ffmpegPath
  }
}

/// Injectable clock for deterministic auto-dismiss timers in tests.
public typealias ConverterClock = NotchClock

/// Cross-platform byte count formatter used for notices and UI labels.
public enum ByteSizeFormat {
  public static func string(from byteCount: Int) -> String {
    string(from: Int64(byteCount))
  }

  public static func string(from byteCount: Int64) -> String {
    let units = ["B", "KB", "MB", "GB"]
    var value = Double(max(0, byteCount))
    var unitIndex = 0
    while value >= 1000 && unitIndex < units.count - 1 {
      value /= 1000
      unitIndex += 1
    }
    if unitIndex == 0 {
      return "\(Int64(value)) B"
    }
    let formatted =
      value >= 10
      ? String(format: "%.0f", value)
      : String(format: "%.1f", value)
    return "\(formatted) \(units[unitIndex])"
  }
}
