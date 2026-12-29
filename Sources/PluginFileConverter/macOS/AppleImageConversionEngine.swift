#if os(macOS)
  import CoreGraphics
  import CoreImage
  import Foundation
  import ImageIO
  import UniformTypeIdentifiers

  /// Offline image conversion engine backed by Apple `ImageIO` and `CoreImage`.
  ///
  /// Dynamically inspects `CGImageDestinationCopyTypeIdentifiers()` so formats whose encoder is
  /// absent on the host (for example, WebP on some macOS builds) are reported gracefully.
  struct AppleImageConversionEngine: ImageConversionEngine {
    let supportedOutputFormats: Set<ConverterOutputFormat>
    /// Applied to every input before it is decoded (see `ImageDimensionLimits`).
    let limits: ImageDimensionLimits
    /// Applied instead of `limits` when the input is a GIF (its first frame is converted).
    let gifLimits: ImageDimensionLimits

    init(
      limits: ImageDimensionLimits = .image,
      gifLimits: ImageDimensionLimits = .gifFrame
    ) {
      self.limits = limits
      self.gifLimits = gifLimits
      let destinationTypes =
        (CGImageDestinationCopyTypeIdentifiers() as? [String]).map(Set.init) ?? []
      let candidates: [ConverterOutputFormat] = [.png, .jpg, .heic, .webp]
      self.supportedOutputFormats = Set(
        candidates.filter { destinationTypes.contains($0.utTypeIdentifier) }
      )
    }

    func convert(input: URL, to format: ConverterOutputFormat, output: URL) async throws {
      try Task.checkCancellation()
      guard format.kind == .image else {
        throw ConversionError.unsupportedConversion(
          from: input.pathExtension.lowercased(), to: format)
      }
      guard supportedOutputFormats.contains(format) else {
        throw ConversionError.encoderUnavailable(format)
      }

      guard let source = CGImageSourceCreateWithURL(input as CFURL, nil) else {
        throw ConversionError.conversionFailed(
          L10n.format("Could not decode image “%@”.", input.lastPathComponent))
      }
      guard CGImageSourceGetCount(source) > 0 else {
        throw ConversionError.emptyMedia(input.lastPathComponent)
      }

      // Refuse an absurd declared size before `CGImageSourceCreateImageAtIndex` allocates it.
      let isGIF = input.pathExtension.lowercased() == "gif"
      try Self.declaredSizeCheck(
        source: source, index: 0, name: input.lastPathComponent,
        limits: isGIF ? gifLimits : limits)

      let rawProperties =
        CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
      let exifOrientation = (rawProperties[kCGImagePropertyOrientation] as? Int32) ?? 1

      guard let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
        throw ConversionError.conversionFailed(
          L10n.format("Could not read frame from “%@”.", input.lastPathComponent))
      }
      try Task.checkCancellation()

      let prepared = Self.prepareImage(
        cgImage,
        exifOrientation: exifOrientation,
        flattenAlphaOntoWhite: format == .jpg
      )
      try Task.checkCancellation()

      let utTypeIdentifier = format.utTypeIdentifier as CFString
      guard
        let destination = CGImageDestinationCreateWithURL(
          output as CFURL, utTypeIdentifier, 1, nil)
      else {
        throw ConversionError.encoderUnavailable(format)
      }

      var options: [CFString: Any] = [
        kCGImagePropertyOrientation: 1
      ]
      switch format {
      case .jpg:
        options[kCGImageDestinationLossyCompressionQuality] = 0.88
      case .heic:
        options[kCGImageDestinationLossyCompressionQuality] = 0.85
      case .webp:
        options[kCGImageDestinationLossyCompressionQuality] = 0.85
      default:
        break
      }

      CGImageDestinationAddImage(destination, prepared, options as CFDictionary)
      guard CGImageDestinationFinalize(destination) else {
        throw ConversionError.conversionFailed(
          L10n.format(
            "Failed to write %1$@ output for “%2$@”.", format.displayName, input.lastPathComponent))
      }
    }

    /// Reads the pixel size ImageIO reports from the header (no decoding) and checks it.
    static func declaredSizeCheck(
      source: CGImageSource,
      index: Int,
      name: String,
      limits: ImageDimensionLimits
    ) throws {
      let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
      try limits.validate(
        width: (properties?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
        height: (properties?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
        name: name
      )
    }

    private static func prepareImage(
      _ cgImage: CGImage,
      exifOrientation: Int32,
      flattenAlphaOntoWhite: Bool
    ) -> CGImage {
      let needsOrientation = exifOrientation != 1
      let hasAlpha =
        switch cgImage.alphaInfo {
        case .premultipliedFirst, .premultipliedLast, .first, .last: true
        default: false
        }
      let needsFlatten = flattenAlphaOntoWhite && hasAlpha

      guard needsOrientation || needsFlatten else { return cgImage }

      var image = CIImage(cgImage: cgImage)
      if needsOrientation {
        image = image.oriented(forExifOrientation: exifOrientation)
      }
      if needsFlatten {
        let white = CIImage(color: .white).cropped(to: image.extent)
        image = image.composited(over: white)
      }

      let context = CIContext(options: [.useSoftwareRenderer: false])
      let colorSpace =
        flattenAlphaOntoWhite
        ? (CGColorSpace(name: CGColorSpace.sRGB) ?? cgImage.colorSpace)
        : (cgImage.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB))
      if let rendered = context.createCGImage(
        image, from: image.extent, format: .RGBA8, colorSpace: colorSpace)
      {
        return rendered
      }
      return cgImage
    }
  }
#endif
