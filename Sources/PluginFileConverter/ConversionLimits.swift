import Foundation

/// Upper bounds on what an image may *declare* before the converter agrees to decode it.
///
/// A small file can expand to gigabytes of pixels (a decompression bomb): the 50 MiB input cap
/// says nothing about the decoded size. ImageIO reports the pixel size from the file header
/// without decoding, so these limits are checked first and a hostile file is refused with a clear
/// error instead of exhausting memory.
public struct ImageDimensionLimits: Sendable, Equatable {
  /// Longest accepted side, in pixels.
  public let maximumDimension: Int
  /// Most pixels one decoded frame may have (`width × height`).
  public let maximumPixels: Int

  public init(maximumDimension: Int, maximumPixels: Int) {
    self.maximumDimension = maximumDimension
    self.maximumPixels = maximumPixels
  }

  /// Still images: 16 384 px per side and 64 megapixels. A decoded 64 MP frame is 256 MiB as
  /// RGBA8, and the converter holds the source and one rendered copy. This covers every phone
  /// sensor (48 MP is 8 064 × 6 048) and large panoramas, and refuses anything beyond.
  public static let image = ImageDimensionLimits(
    maximumDimension: 16_384, maximumPixels: 64_000_000)

  /// One GIF frame: 8 192 px per side and 16 megapixels (64 MiB as RGBA8). A GIF is decoded frame
  /// by frame, up to `AppleMediaConversionEngine.maxGIFToMP4Frames` of them, and the format
  /// itself allows 65 535 × 65 535, so the budget is much tighter than for a still image.
  public static let gifFrame = ImageDimensionLimits(
    maximumDimension: 8_192, maximumPixels: 16_000_000)

  /// Throws `ConversionError.imageTooLarge` when the declared size is above a limit, and
  /// `ConversionError.imageSizeUnreadable` when the file declares none (it is then not decoded
  /// either: an unknown size cannot be bounded).
  public func validate(width: Int?, height: Int?, name: String) throws {
    guard let width, let height, width > 0, height > 0 else {
      throw ConversionError.imageSizeUnreadable(name)
    }
    let (pixels, overflow) = width.multipliedReportingOverflow(by: height)
    if overflow || pixels > maximumPixels || max(width, height) > maximumDimension {
      throw ConversionError.imageTooLarge(
        name: name,
        width: width,
        height: height,
        maximumDimension: maximumDimension,
        maximumPixels: maximumPixels
      )
    }
  }
}

/// Bounds on document conversion output.
public enum DocumentLimits {
  /// Most pages a TXT / Markdown / RTF → PDF conversion may produce. A 50 MiB text file would
  /// otherwise lay out tens of thousands of pages and grow the PDF without bound. 500 pages is
  /// roughly 1.2 MB of plain text at the converter's 11 pt layout.
  public static let maximumPDFPages = 500
}
