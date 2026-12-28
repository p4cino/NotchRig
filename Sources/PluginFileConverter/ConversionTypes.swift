import Foundation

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
      "“\(name)” is not a supported file type."
    case .unsupportedConversion(let ext, let target):
      "Cannot convert .\(ext) to \(target.displayName)."
    case .encoderUnavailable(let format):
      "\(format.displayName) encoding is not available on this Mac."
    case .ffmpegRequired(let format):
      "\(format.displayName) conversion requires configuring a local ffmpeg path in Settings."
    case .invalidFFmpegPath(let reason):
      "Invalid ffmpeg path: \(reason)"
    case .ffmpegFailed(let exitCode, let detail):
      detail.isEmpty
        ? "ffmpeg exited with status \(exitCode)."
        : "ffmpeg failed (\(exitCode)): \(detail)"
    case .notARegularFile(let name):
      "“\(name)” is not a regular file."
    case .symlinkRefused(let name):
      "Symbolic links are not accepted (“\(name)”)."
    case .fileTooLarge(let name, let maxBytes):
      "“\(name)” exceeds the \(ByteSizeFormat.string(from: maxBytes)) limit."
    case .invalidOutputPath:
      "Refused to access a path outside the converter's private output folder."
    case .workspaceClosed:
      "The converter session has been closed."
    case .lockedDocument(let name):
      "“\(name)” is password-protected and cannot be extracted."
    case .invalidTextEncoding(let name):
      "“\(name)” could not be decoded as UTF-8 text."
    case .noVideoTrack(let name):
      "“\(name)” does not contain a video track."
    case .emptyMedia(let name):
      "“\(name)” has no playable frames or duration."
    case .imageTooLarge(let name, let width, let height, let maximumDimension, let maximumPixels):
      "“\(name)” is \(width) × \(height) px, above the limit of \(maximumDimension) px per side and \(maximumPixels / 1_000_000) megapixels."
    case .imageSizeUnreadable(let name):
      "The pixel size of “\(name)” could not be read, so it was not opened."
    case .documentTooLong(let name, let maximumPages):
      "“\(name)” would produce more than \(maximumPages) PDF pages."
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
      return "Requires configuring local ffmpeg in Settings"
    }
    if format.kind == .image && !availableImageOutputs.contains(format) {
      return "\(format.displayName) encoder is unavailable on this Mac"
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
public struct ConverterClock: Sendable {
  public let now: @MainActor @Sendable () -> Date
  public let sleep: @MainActor @Sendable (TimeInterval) async throws -> Void

  public init(
    now: @escaping @MainActor @Sendable () -> Date,
    sleep: @escaping @MainActor @Sendable (TimeInterval) async throws -> Void
  ) {
    self.now = now
    self.sleep = sleep
  }

  public static let system = ConverterClock(
    now: { Date() },
    sleep: { seconds in
      try await Task.sleep(for: .seconds(seconds))
    }
  )
}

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
