import Foundation

/// High-level media category for an input file.
public enum ConverterMediaKind: String, Sendable, Hashable, CaseIterable {
  case image
  case video
  case animatedImage
  case audio
  case document
}

/// Formats the converter can produce.
public enum ConverterOutputFormat: String, Sendable, Hashable, CaseIterable, Identifiable {
  case png
  case jpg
  case heic
  case webp
  case mp4
  case m4a
  case gif
  case mp3
  case pdf
  case txt

  public var id: String { rawValue }

  /// Lowercase file extension without a leading dot.
  public var fileExtension: String { rawValue }

  /// Short uppercase label suitable for notch UI pills.
  public var displayName: String {
    switch self {
    case .png: "PNG"
    case .jpg: "JPG"
    case .heic: "HEIC"
    case .webp: "WebP"
    case .mp4: "MP4"
    case .m4a: "M4A"
    case .gif: "GIF"
    case .mp3: "MP3"
    case .pdf: "PDF"
    case .txt: "TXT"
    }
  }

  /// Broad category of the output format.
  public var kind: ConverterMediaKind {
    switch self {
    case .png, .jpg, .heic, .webp: .image
    case .mp4: .video
    case .gif: .animatedImage
    case .m4a, .mp3: .audio
    case .pdf, .txt: .document
    }
  }

  /// Uniform type identifier string for ImageIO / AVFoundation checks.
  public var utTypeIdentifier: String {
    switch self {
    case .png: "public.png"
    case .jpg: "public.jpeg"
    case .heic: "public.heic"
    case .webp: "org.webmproject.webp"
    case .mp4: "public.mpeg-4"
    case .m4a: "com.apple.m4a-audio"
    case .gif: "com.compuserve.gif"
    case .mp3: "public.mp3"
    case .pdf: "com.adobe.pdf"
    case .txt: "public.plain-text"
    }
  }

  /// Whether producing this output requires a user-configured local `ffmpeg` binary.
  public var requiresFFmpeg: Bool {
    self == .mp3
  }
}

/// Supported input formats and the single source of truth for `FileDropOffer`.
public enum ConverterFormat {
  public static let imageExtensions: Set<String> = [
    "png", "jpg", "jpeg", "webp", "heic", "tiff", "bmp",
  ]
  public static let videoExtensions: Set<String> = ["mp4", "mov", "m4v"]
  public static let animatedImageExtensions: Set<String> = ["gif"]
  public static let audioExtensions: Set<String> = ["m4a", "wav", "mp3", "aac"]
  public static let documentExtensions: Set<String> = ["pdf", "txt", "rtf", "md"]

  /// Exact lowercase extensions accepted by `FileConverterPlugin.fileDropOffer`.
  public static let supportedInputExtensions: Set<String> =
    imageExtensions
    .union(videoExtensions)
    .union(animatedImageExtensions)
    .union(audioExtensions)
    .union(documentExtensions)

  /// Maximum number of files accepted in a single drop or conversion batch.
  public static let maximumFileCount = 10

  /// Normalizes equivalent input extensions (for example, `jpeg` -> `jpg`).
  public static func canonicalExtension(for rawExtension: String) -> String {
    let lower = rawExtension.lowercased()
    return lower == "jpeg" ? "jpg" : lower
  }

  /// Classifies a file extension into its media category, or `nil` if unsupported.
  public static func mediaKind(forExtension rawExtension: String) -> ConverterMediaKind? {
    let ext = rawExtension.lowercased()
    if imageExtensions.contains(ext) { return .image }
    if videoExtensions.contains(ext) { return .video }
    if animatedImageExtensions.contains(ext) { return .animatedImage }
    if audioExtensions.contains(ext) { return .audio }
    if documentExtensions.contains(ext) { return .document }
    return nil
  }

  /// Returns `true` when `url` is a non-directory path with a supported input extension.
  public static func isSupportedInput(_ url: URL) -> Bool {
    guard !url.hasDirectoryPath else { return false }
    return supportedInputExtensions.contains(url.pathExtension.lowercased())
  }
}
