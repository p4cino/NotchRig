#if os(macOS)
  import AVFoundation
  import CoreGraphics
  import CoreImage
  import CoreVideo
  import Foundation
  import ImageIO
  import UniformTypeIdentifiers

  /// Offline media conversion engine backed by `AVFoundation`, `ImageIO`, and optional local `ffmpeg`.
  ///
  /// Uses cooperative `Task` cancellation for `AVAssetExportSession` (which is not `Sendable`) and
  /// `FFmpegRunner`'s `Mutex`-guarded process-group `SIGKILL` for synchronous `cancelAll()` on `stop()`.
  struct AppleMediaConversionEngine: MediaConversionEngine {
    private static let maxGIFFrames = 120
    private static let maxGIFDimension: CGFloat = 640
    private static let gifFramesPerSecond: Double = 10
    static let maxGIFToMP4Frames = 600
    private static let maxGIFToMP4Dimension: Int = 1920

    private let ffmpegRunner = FFmpegRunner()
    /// Declared size a GIF frame may have before it is decoded (`ImageDimensionLimits.gifFrame`).
    private let gifLimits: ImageDimensionLimits

    init(gifLimits: ImageDimensionLimits = .gifFrame) {
      self.gifLimits = gifLimits
    }

    func validateFFmpegPath(_ path: String?) -> Result<String, ConversionError> {
      FFmpegRunner.validateExecutable(at: path)
    }

    func convert(
      input: URL,
      to format: ConverterOutputFormat,
      output: URL,
      ffmpegPath: String?
    ) async throws {
      try Task.checkCancellation()

      if format == .mp3 {
        let executable = try resolveFFmpegOrThrow(ffmpegPath, for: format)
        try await ffmpegRunner.runConversion(
          executable: executable, input: input, to: format, output: output)
        return
      }

      let inputExt = input.pathExtension.lowercased()

      switch format {
      case .mp4:
        if inputExt == "gif" {
          try await convertGIFToMP4(input: input, output: output)
        } else {
          try await exportWithAVFoundation(
            input: input,
            output: output,
            presetName: AVAssetExportPresetHighestQuality,
            fileType: .mp4,
            ffmpegFallback: ffmpegPath,
            format: .mp4
          )
        }

      case .m4a:
        try await exportWithAVFoundation(
          input: input,
          output: output,
          presetName: AVAssetExportPresetAppleM4A,
          fileType: .m4a,
          ffmpegFallback: ffmpegPath,
          format: .m4a
        )

      case .gif:
        try await convertVideoToGIF(input: input, output: output)

      default:
        throw ConversionError.unsupportedConversion(from: inputExt, to: format)
      }
    }

    func cancelAll() {
      ffmpegRunner.cancelAll()
    }

    // MARK: AVAssetExportSession

    private func exportWithAVFoundation(
      input: URL,
      output: URL,
      presetName: String,
      fileType: AVFileType,
      ffmpegFallback: String?,
      format: ConverterOutputFormat
    ) async throws {
      let asset = AVURLAsset(url: input)
      let duration = try await asset.load(.duration)
      let durationSeconds = CMTimeGetSeconds(duration)
      guard durationSeconds.isFinite && durationSeconds > 0 else {
        throw ConversionError.emptyMedia(input.lastPathComponent)
      }

      if let session = AVAssetExportSession(asset: asset, presetName: presetName) {
        let supportedTypes = session.supportedFileTypes
        if supportedTypes.contains(fileType) {
          try Task.checkCancellation()
          do {
            try await session.export(to: output, as: fileType)
            return
          } catch is CancellationError {
            throw CancellationError()
          } catch {
            // Fall through to optional local ffmpeg if configured.
            if let executable = try? validateFFmpegPath(ffmpegFallback).get() {
              try? FileManager.default.removeItem(at: output)
              try await ffmpegRunner.runConversion(
                executable: executable, input: input, to: format, output: output)
              return
            }
            throw ConversionError.conversionFailed(
              L10n.format(
                "Could not export “%1$@” to %2$@: %3$@", input.lastPathComponent,
                format.displayName, error.localizedDescription)
            )
          }
        }
      }

      if let executable = try? validateFFmpegPath(ffmpegFallback).get() {
        try await ffmpegRunner.runConversion(
          executable: executable, input: input, to: format, output: output)
        return
      }

      throw ConversionError.conversionFailed(
        L10n.format(
          "Native export from .%1$@ to %2$@ is not supported without local ffmpeg.",
          input.pathExtension.lowercased(), format.displayName)
      )
    }

    // MARK: Video -> Animated GIF (AVAssetImageGenerator + ImageIO)

    private func convertVideoToGIF(input: URL, output: URL) async throws {
      let asset = AVURLAsset(url: input)
      let videoTracks = try await asset.loadTracks(withMediaType: .video)
      guard !videoTracks.isEmpty else {
        throw ConversionError.noVideoTrack(input.lastPathComponent)
      }

      let duration = try await asset.load(.duration)
      let durationSeconds = CMTimeGetSeconds(duration)
      guard durationSeconds.isFinite && durationSeconds > 0 else {
        throw ConversionError.emptyMedia(input.lastPathComponent)
      }

      let generator = AVAssetImageGenerator(asset: asset)
      generator.appliesPreferredTrackTransform = true
      generator.maximumSize = CGSize(width: Self.maxGIFDimension, height: Self.maxGIFDimension)
      generator.requestedTimeToleranceBefore = CMTime(seconds: 0.05, preferredTimescale: 600)
      generator.requestedTimeToleranceAfter = CMTime(seconds: 0.05, preferredTimescale: 600)

      let idealCount = max(1, Int((durationSeconds * Self.gifFramesPerSecond).rounded(.up)))
      let frameCount = min(Self.maxGIFFrames, idealCount)
      let frameDelay = max(0.05, durationSeconds / Double(frameCount))

      guard
        let destination = CGImageDestinationCreateWithURL(
          output as CFURL, UTType.gif.identifier as CFString, frameCount, nil)
      else {
        throw ConversionError.encoderUnavailable(.gif)
      }

      let fileProperties: [CFString: Any] = [
        kCGImagePropertyGIFDictionary: [
          kCGImagePropertyGIFLoopCount: 0
        ]
      ]
      CGImageDestinationSetProperties(destination, fileProperties as CFDictionary)

      let frameProperties: [CFString: Any] = [
        kCGImagePropertyGIFDictionary: [
          kCGImagePropertyGIFDelayTime: frameDelay,
          kCGImagePropertyGIFUnclampedDelayTime: frameDelay,
        ]
      ]

      var addedFrames = 0
      for index in 0..<frameCount {
        try Task.checkCancellation()
        let seconds = Double(index) * (durationSeconds / Double(frameCount))
        let time = CMTime(seconds: seconds, preferredTimescale: 600)
        let (cgImage, _) = try await generator.image(at: time)
        CGImageDestinationAddImage(destination, cgImage, frameProperties as CFDictionary)
        addedFrames += 1
      }

      guard addedFrames > 0 else {
        throw ConversionError.emptyMedia(input.lastPathComponent)
      }
      guard CGImageDestinationFinalize(destination) else {
        throw ConversionError.conversionFailed(
          L10n.format("Failed to finalize animated GIF for “%@”.", input.lastPathComponent))
      }
    }

    // MARK: Animated GIF -> MP4 (CGImageSource + AVAssetWriter)

    private func convertGIFToMP4(input: URL, output: URL) async throws {
      guard let source = CGImageSourceCreateWithURL(input as CFURL, nil) else {
        throw ConversionError.conversionFailed(
          L10n.format("Could not decode GIF “%@”.", input.lastPathComponent))
      }
      let totalFrames = CGImageSourceGetCount(source)
      guard totalFrames > 0 else {
        throw ConversionError.emptyMedia(input.lastPathComponent)
      }

      let frameCount = min(totalFrames, Self.maxGIFToMP4Frames)
      // Check the declared size of the first frame before decoding it; later frames are checked
      // the same way in the loop, because a GIF frame is decoded one at a time.
      try AppleImageConversionEngine.declaredSizeCheck(
        source: source, index: 0, name: input.lastPathComponent, limits: gifLimits)
      guard let firstImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
        throw ConversionError.emptyMedia(input.lastPathComponent)
      }

      // H.264 requires even width and height.
      let (targetWidth, targetHeight) = Self.evenVideoSize(
        width: firstImage.width,
        height: firstImage.height,
        maxDimension: Self.maxGIFToMP4Dimension
      )

      let writer = try AVAssetWriter(outputURL: output, fileType: .mp4)
      let videoSettings: [String: Any] = [
        AVVideoCodecKey: AVVideoCodecType.h264,
        AVVideoWidthKey: targetWidth,
        AVVideoHeightKey: targetHeight,
      ]
      let inputWriter = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
      inputWriter.expectsMediaDataInRealTime = false

      let pixelAttributes: [String: Any] = [
        kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32ARGB),
        kCVPixelBufferWidthKey as String: targetWidth,
        kCVPixelBufferHeightKey as String: targetHeight,
      ]
      let adaptor = AVAssetWriterInputPixelBufferAdaptor(
        assetWriterInput: inputWriter,
        sourcePixelBufferAttributes: pixelAttributes
      )

      guard writer.canAdd(inputWriter) else {
        throw ConversionError.conversionFailed(
          L10n.string("Could not configure MP4 video encoder."))
      }
      writer.add(inputWriter)

      guard writer.startWriting() else {
        throw ConversionError.conversionFailed(
          writer.error?.localizedDescription ?? L10n.string("Could not start MP4 writer."))
      }
      writer.startSession(atSourceTime: .zero)

      let ciContext = CIContext(options: nil)
      var currentTime = CMTime.zero

      do {
        for index in 0..<frameCount {
          try Task.checkCancellation()
          try AppleImageConversionEngine.declaredSizeCheck(
            source: source, index: index, name: input.lastPathComponent, limits: gifLimits)
          guard let frameImage = CGImageSourceCreateImageAtIndex(source, index, nil) else {
            continue
          }
          let delay = Self.gifFrameDelay(in: source, at: index)

          // This could be `requestMediaDataWhenReady(on:using:)`, and was left as it is on purpose:
          // that callback is a `@Sendable` closure on a serial queue, so the writer, its input, the
          // adaptor, the `CGImageSource` and the mutable frame state (none of them `Sendable`)
          // would have to be wrapped in `nonisolated(unsafe)` / an unchecked `Sendable`, which the
          // codebase forbids. The loop only runs during a user-started conversion, is bounded to
          // `maxGIFToMP4Frames` frames and checks cancellation on every pass.
          while !inputWriter.isReadyForMoreMediaData {
            try Task.checkCancellation()
            await Task.yield()
          }

          guard
            let pixelBuffer = Self.makePixelBuffer(
              from: frameImage,
              width: targetWidth,
              height: targetHeight,
              pool: adaptor.pixelBufferPool,
              ciContext: ciContext
            )
          else {
            throw ConversionError.conversionFailed(
              L10n.string("Could not allocate video frame buffer."))
          }

          if !adaptor.append(pixelBuffer, withPresentationTime: currentTime) {
            throw ConversionError.conversionFailed(
              writer.error?.localizedDescription ?? L10n.string("Failed to append video frame."))
          }
          currentTime = CMTimeAdd(currentTime, CMTime(seconds: delay, preferredTimescale: 600))
        }
      } catch {
        inputWriter.markAsFinished()
        writer.cancelWriting()
        throw error
      }

      inputWriter.markAsFinished()
      await writer.finishWriting()
      if writer.status != .completed {
        throw ConversionError.conversionFailed(
          writer.error?.localizedDescription ?? L10n.string("MP4 export did not complete."))
      }
    }

    // MARK: Helpers

    private func resolveFFmpegOrThrow(_ path: String?, for format: ConverterOutputFormat) throws
      -> String
    {
      switch validateFFmpegPath(path) {
      case .success(let resolved):
        return resolved
      case .failure:
        throw ConversionError.ffmpegRequired(format)
      }
    }

    private static func evenVideoSize(width: Int, height: Int, maxDimension: Int) -> (Int, Int) {
      var w = max(2, width)
      var h = max(2, height)
      let longest = max(w, h)
      if longest > maxDimension {
        let scale = Double(maxDimension) / Double(longest)
        w = max(2, Int((Double(w) * scale).rounded()))
        h = max(2, Int((Double(h) * scale).rounded()))
      }
      if w % 2 != 0 { w -= 1 }
      if h % 2 != 0 { h -= 1 }
      return (max(2, w), max(2, h))
    }

    private static func gifFrameDelay(in source: CGImageSource, at index: Int) -> Double {
      guard
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
        let gifDict = properties[kCGImagePropertyGIFDictionary] as? [CFString: Any]
      else {
        return 0.1
      }
      let raw =
        (gifDict[kCGImagePropertyGIFUnclampedDelayTime] as? Double)
        ?? (gifDict[kCGImagePropertyGIFDelayTime] as? Double)
        ?? 0.1
      return max(0.02, raw)
    }

    private static func makePixelBuffer(
      from cgImage: CGImage,
      width: Int,
      height: Int,
      pool: CVPixelBufferPool?,
      ciContext: CIContext
    ) -> CVPixelBuffer? {
      var pixelBuffer: CVPixelBuffer?
      if let pool {
        CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pixelBuffer)
      } else {
        CVPixelBufferCreate(
          kCFAllocatorDefault,
          width,
          height,
          kCVPixelFormatType_32ARGB,
          nil,
          &pixelBuffer
        )
      }
      guard let buffer = pixelBuffer else { return nil }

      var image = CIImage(cgImage: cgImage)
      let extent = image.extent
      if extent.width > 0 && extent.height > 0 {
        let scaleX = CGFloat(width) / extent.width
        let scaleY = CGFloat(height) / extent.height
        image = image.transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
      }
      let background = CIImage(color: .white).cropped(
        to: CGRect(x: 0, y: 0, width: width, height: height))
      let composited = image.composited(over: background)

      ciContext.render(
        composited,
        to: buffer,
        bounds: CGRect(x: 0, y: 0, width: width, height: height),
        colorSpace: CGColorSpaceCreateDeviceRGB()
      )
      return buffer
    }
  }
#endif
