#if os(macOS)
  import CoreGraphics
  import Foundation
  import ImageIO
  import UniformTypeIdentifiers

  /// Normalizes orientation, caps size, and creates previews off the main actor via ImageIO.
  struct ImageThumbnailer: ImageProcessor {
    static let maxNormalizedPixelSize = 4096

    func processImageData(
      _ data: Data,
      maxThumbnailPixels: Int,
      maxInputBytes: Int,
      maxPixelCount: Int,
      maxStoredBytes: Int
    ) async -> ProcessedImage? {
      guard
        !Task.isCancelled,
        !data.isEmpty,
        data.count <= maxInputBytes,
        maxThumbnailPixels > 0,
        maxPixelCount > 0,
        maxStoredBytes > 0
      else {
        return nil
      }

      return await withCheckedContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async {
          let result = Self.processSync(
            data,
            maxThumbnailPixels: maxThumbnailPixels,
            maxPixelCount: maxPixelCount,
            maxStoredBytes: maxStoredBytes
          )
          continuation.resume(returning: result)
        }
      }
    }

    private static func processSync(
      _ data: Data,
      maxThumbnailPixels: Int,
      maxPixelCount: Int,
      maxStoredBytes: Int
    ) -> ProcessedImage? {
      let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
      guard
        let source = CGImageSourceCreateWithData(data as CFData, sourceOptions),
        CGImageSourceGetCount(source) > 0
      else {
        return nil
      }

      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
      guard
        let pixelWidth = (properties?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
        let pixelHeight = (properties?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
        pixelWidth > 0,
        pixelHeight > 0
      else {
        return nil
      }

      let (product, overflow) = pixelWidth.multipliedReportingOverflow(by: pixelHeight)
      guard !overflow, product <= maxPixelCount else {
        return nil
      }

      let orientation = (properties?[kCGImagePropertyOrientation] as? NSNumber)?.uint32Value ?? 1
      let swapsAxes = (5...8).contains(orientation)
      let displayWidth = swapsAxes ? pixelHeight : pixelWidth
      let displayHeight = swapsAxes ? pixelWidth : pixelHeight
      let normalizedMaxPixels = min(max(displayWidth, displayHeight), maxNormalizedPixelSize)

      var candidateSizes: [Int] = []
      for size in [normalizedMaxPixels, 2048, 1280, 1024]
      where size <= normalizedMaxPixels && !candidateSizes.contains(size) {
        candidateSizes.append(size)
      }
      candidateSizes.sort(by: >)

      var chosenImage: CGImage?
      var storedData: Data?
      var lastDecoded: CGImage?

      for size in candidateSizes {
        guard let image = makeThumbnail(from: source, maxPixelSize: size) else {
          continue
        }
        lastDecoded = image
        if let png = encodePNG(image), png.count <= maxStoredBytes {
          chosenImage = image
          storedData = png
          break
        }
      }

      if storedData == nil {
        let fallbackImage =
          lastDecoded
          ?? makeThumbnail(from: source, maxPixelSize: min(normalizedMaxPixels, 2048))
        if let fallbackImage {
          for quality in [0.85, 0.70] {
            if let jpeg = encodeJPEG(fallbackImage, quality: quality),
              jpeg.count <= maxStoredBytes
            {
              chosenImage = fallbackImage
              storedData = jpeg
              break
            }
          }
        }
      }

      guard
        let chosenImage,
        let storedData,
        let thumbnail = makeThumbnail(from: source, maxPixelSize: maxThumbnailPixels),
        let thumbnailPNG = encodePNG(thumbnail)
      else {
        return nil
      }

      return ProcessedImage(
        width: chosenImage.width,
        height: chosenImage.height,
        byteCount: data.count,
        thumbnailPNG: thumbnailPNG,
        storedData: storedData
      )
    }

    private static func makeThumbnail(from source: CGImageSource, maxPixelSize: Int) -> CGImage? {
      let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        kCGImageSourceShouldCacheImmediately: true,
      ]
      return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private static func encodePNG(_ image: CGImage) -> Data? {
      let output = NSMutableData()
      guard
        let destination = CGImageDestinationCreateWithData(
          output,
          UTType.png.identifier as CFString,
          1,
          nil
        )
      else {
        return nil
      }
      CGImageDestinationAddImage(destination, image, nil)
      guard CGImageDestinationFinalize(destination) else {
        return nil
      }
      return output as Data
    }

    private static func encodeJPEG(_ image: CGImage, quality: Double) -> Data? {
      let output = NSMutableData()
      guard
        let destination = CGImageDestinationCreateWithData(
          output,
          UTType.jpeg.identifier as CFString,
          1,
          nil
        )
      else {
        return nil
      }
      let options: [CFString: Any] = [
        kCGImageDestinationLossyCompressionQuality: quality
      ]
      CGImageDestinationAddImage(destination, image, options as CFDictionary)
      guard CGImageDestinationFinalize(destination) else {
        return nil
      }
      return output as Data
    }
  }
#endif
