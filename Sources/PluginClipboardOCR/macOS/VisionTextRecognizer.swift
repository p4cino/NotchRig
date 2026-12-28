#if os(macOS)
  import CoreGraphics
  import Foundation
  import ImageIO
  import Synchronization
  import Vision

  /// Runs on-device text recognition using Apple Vision with cancellation support.
  struct VisionTextRecognizer: TextRecognizer {
    static let defaultMaxInputBytes = 16 * 1024 * 1024
    static let defaultMaxPixelCount = 64_000_000

    private let maxInputBytes: Int
    private let maxPixelCount: Int

    init(
      maxInputBytes: Int = VisionTextRecognizer.defaultMaxInputBytes,
      maxPixelCount: Int = VisionTextRecognizer.defaultMaxPixelCount
    ) {
      self.maxInputBytes = maxInputBytes
      self.maxPixelCount = maxPixelCount
    }

    func recognizeText(in imageData: Data, languages: [String]) async throws -> OCRResult {
      guard !imageData.isEmpty else {
        throw OCRError.emptyImageData
      }
      guard imageData.count <= maxInputBytes else {
        throw OCRError.imageTooLarge(maxBytes: maxInputBytes)
      }
      try Task.checkCancellation()

      let requestedLanguages = languages.isEmpty ? ["pl-PL", "en-US"] : languages
      let maxPixelCount = self.maxPixelCount
      let cancellation = CancellationFlag()

      return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
          DispatchQueue.global(qos: .userInitiated).async {
            let result = Self.performRecognition(
              imageData: imageData,
              languages: requestedLanguages,
              maxPixelCount: maxPixelCount,
              cancellation: cancellation
            )
            continuation.resume(with: result)
          }
        }
      } onCancel: {
        cancellation.cancel()
      }
    }

    /// Recognises text in an image that is already in memory, such as a screen region.
    func recognizeText(in cgImage: CGImage, languages: [String]) async throws -> OCRResult {
      let (product, overflow) = cgImage.width.multipliedReportingOverflow(by: cgImage.height)
      guard cgImage.width > 0, cgImage.height > 0 else { throw OCRError.unreadableImage }
      guard !overflow, product <= maxPixelCount else { throw OCRError.imageDimensionsTooLarge }
      try Task.checkCancellation()

      let requestedLanguages = languages.isEmpty ? ["pl-PL", "en-US"] : languages
      let cancellation = CancellationFlag()
      return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
          DispatchQueue.global(qos: .userInitiated).async {
            let result = Self.performRequest(
              on: cgImage, orientation: .up, languages: requestedLanguages,
              cancellation: cancellation)
            continuation.resume(with: result)
          }
        }
      } onCancel: {
        cancellation.cancel()
      }
    }

    private static func performRecognition(
      imageData: Data,
      languages: [String],
      maxPixelCount: Int,
      cancellation: CancellationFlag
    ) -> Result<OCRResult, any Error> {
      if cancellation.isCancelled {
        return .failure(CancellationError())
      }

      let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
      guard
        let source = CGImageSourceCreateWithData(imageData as CFData, sourceOptions),
        CGImageSourceGetCount(source) > 0
      else {
        return .failure(OCRError.unreadableImage)
      }

      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
      guard
        let pixelWidth = (properties?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
        let pixelHeight = (properties?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
        pixelWidth > 0,
        pixelHeight > 0
      else {
        return .failure(OCRError.unreadableImage)
      }

      let (product, overflow) = pixelWidth.multipliedReportingOverflow(by: pixelHeight)
      if overflow || product > maxPixelCount {
        return .failure(OCRError.imageDimensionsTooLarge)
      }

      guard let cgImage = CGImageSourceCreateImageAtIndex(source, 0, sourceOptions) else {
        return .failure(OCRError.unreadableImage)
      }

      let rawOrientation = (properties?[kCGImagePropertyOrientation] as? NSNumber)?.uint32Value
      let orientation = rawOrientation.flatMap(CGImagePropertyOrientation.init(rawValue:)) ?? .up

      return performRequest(
        on: cgImage, orientation: orientation, languages: languages, cancellation: cancellation)
    }

    /// Runs one accurate-level recognition request on an already decoded image.
    private static func performRequest(
      on cgImage: CGImage,
      orientation: CGImagePropertyOrientation,
      languages: [String],
      cancellation: CancellationFlag
    ) -> Result<OCRResult, any Error> {
      let request = VNRecognizeTextRequest()
      request.recognitionLevel = .accurate
      request.usesLanguageCorrection = true
      request.automaticallyDetectsLanguage = false
      request.recognitionLanguages = languages
      request.progressHandler = { req, _, _ in
        if cancellation.isCancelled {
          req.cancel()
        }
      }

      if cancellation.isCancelled {
        return .failure(CancellationError())
      }

      let handler = VNImageRequestHandler(cgImage: cgImage, orientation: orientation, options: [:])
      do {
        try handler.perform([request])
      } catch {
        if cancellation.isCancelled {
          return .failure(CancellationError())
        }
        return .failure(OCRError.recognitionFailed(error.localizedDescription))
      }

      if cancellation.isCancelled {
        return .failure(CancellationError())
      }

      let observations = request.results ?? []
      let lines = observations.compactMap { observation -> String? in
        guard let text = observation.topCandidates(1).first?.string else { return nil }
        let trimmed = trimTrailingWhitespace(text)
        return trimmed.isEmpty ? nil : trimmed
      }
      let joined = lines.joined(separator: "\n")
      guard !joined.isEmpty else {
        return .failure(OCRError.noTextFound)
      }

      return .success(
        OCRResult(text: joined, lineCount: lines.count, languages: languages)
      )
    }

    private static func trimTrailingWhitespace(_ line: String) -> String {
      var end = line.endIndex
      while end > line.startIndex {
        let previous = line.index(before: end)
        if line[previous].isWhitespace {
          end = previous
        } else {
          break
        }
      }
      return String(line[..<end])
    }
  }

  /// Thread-safe cancellation flag shared between `withTaskCancellationHandler` and Vision.
  private final class CancellationFlag: Sendable {
    private let cancelled = Mutex(false)

    var isCancelled: Bool {
      cancelled.withLock { $0 }
    }

    func cancel() {
      cancelled.withLock { $0 = true }
    }
  }
#endif
