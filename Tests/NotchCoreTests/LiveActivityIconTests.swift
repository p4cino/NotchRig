#if os(macOS)
  import CoreGraphics
  import Foundation
  import ImageIO
  import Testing
  import UniformTypeIdentifiers

  @testable import NotchCore

  struct LiveActivityIconTests {
    private static func makePNG(
      width: Int,
      height: Int,
      red: CGFloat = 0.8,
      green: CGFloat = 0.2,
      blue: CGFloat = 0.4
    ) throws -> (image: CGImage, data: Data) {
      let colorSpace = CGColorSpaceCreateDeviceRGB()
      let context = try #require(
        CGContext(
          data: nil,
          width: width,
          height: height,
          bitsPerComponent: 8,
          bytesPerRow: 0,
          space: colorSpace,
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
      )
      context.setFillColor(red: red, green: green, blue: blue, alpha: 1.0)
      context.fill(CGRect(x: 0, y: 0, width: width, height: height))
      let image = try #require(context.makeImage())

      let output = NSMutableData()
      let destination = try #require(
        CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil)
      )
      CGImageDestinationAddImage(destination, image, nil)
      #expect(CGImageDestinationFinalize(destination))
      return (image, output as Data)
    }

    @Test func decodesAndScalesValidPNGWithinMaximumPixels() async throws {
      let (_, png) = try Self.makePNG(width: 128, height: 64)
      let decoded = try #require(
        await LiveActivityThumbnailDecoder.decode(data: png, maximumPixels: 32)
      )
      #expect(max(decoded.width, decoded.height) <= 32)
      #expect(decoded.width > decoded.height)

      let fractional = try #require(
        await LiveActivityThumbnailDecoder.decode(data: png, maximumPixels: 32.2)
      )
      #expect(max(fractional.width, fractional.height) <= 33)
    }

    @Test func rejectsEmptyCorruptInvalidPixelBoundsAndOversizedData() async throws {
      let (_, png) = try Self.makePNG(width: 32, height: 32)
      #expect(await LiveActivityThumbnailDecoder.decode(data: Data(), maximumPixels: 32) == nil)
      #expect(
        await LiveActivityThumbnailDecoder.decode(
          data: Data("not an image".utf8),
          maximumPixels: 32
        ) == nil
      )
      #expect(await LiveActivityThumbnailDecoder.decode(data: png, maximumPixels: 0) == nil)
      #expect(await LiveActivityThumbnailDecoder.decode(data: png, maximumPixels: -8) == nil)
      #expect(await LiveActivityThumbnailDecoder.decode(data: png, maximumPixels: .nan) == nil)
      #expect(await LiveActivityThumbnailDecoder.decode(data: png, maximumPixels: .infinity) == nil)
      #expect(
        await LiveActivityThumbnailDecoder.decode(
          data: Data(count: LiveActivityThumbnailDecoder.maximumBytes + 1),
          maximumPixels: 32
        ) == nil
      )
    }

    @MainActor
    @Test func cacheStoresHitsFailuresDistinctSizesEvictsLRUAndTouches() throws {
      let (imageA, dataA) = try Self.makePNG(width: 16, height: 16, red: 1, green: 0, blue: 0)
      let (_, dataB) = try Self.makePNG(width: 24, height: 24, red: 0, green: 1, blue: 0)
      let (_, dataC) = try Self.makePNG(width: 32, height: 32, red: 0, green: 0, blue: 1)

      let cache = LiveActivityThumbnailCache(capacity: 2)
      let keyA32 = LiveActivityThumbnailCache.Key(data: dataA, maxPixels: 32)
      let keyA64 = LiveActivityThumbnailCache.Key(data: dataA, maxPixels: 64)
      let keyB = LiveActivityThumbnailCache.Key(data: dataB, maxPixels: 32)
      let keyC = LiveActivityThumbnailCache.Key(data: dataC, maxPixels: 32)

      // Miss -> image hit, distinct maxPixels is a separate key.
      #expect(cache.entry(for: keyA32) == nil)
      cache.store(.image(imageA), for: keyA32)
      if case .image(let cached) = cache.entry(for: keyA32) {
        #expect(cached.width == 16)
        #expect(cached.height == 16)
      } else {
        Issue.record("Expected cached image for keyA32")
      }
      #expect(cache.entry(for: keyA64) == nil)

      // Failure hit is cached distinctly.
      cache.store(.failed, for: keyB)
      if case .failed = cache.entry(for: keyB) {
        // Expected.
      } else {
        Issue.record("Expected cached failure for keyB")
      }

      // Evicting without touch drops oldest (keyA32).
      cache.store(.image(imageA), for: keyC)
      #expect(cache.entry(for: keyA32) == nil)
      #expect(cache.entry(for: keyB) != nil)
      #expect(cache.entry(for: keyC) != nil)

      // Touching keyB promotes it over keyC, so inserting keyA64 evicts keyC.
      cache.touch(keyB)
      cache.touch(keyA32)  // Missing key is a no-op.
      cache.store(.image(imageA), for: keyA64)
      #expect(cache.entry(for: keyB) != nil)
      #expect(cache.entry(for: keyC) == nil)
      #expect(cache.entry(for: keyA64) != nil)
      #expect(cache.entry(for: keyA32) == nil)
    }
  }
#endif
