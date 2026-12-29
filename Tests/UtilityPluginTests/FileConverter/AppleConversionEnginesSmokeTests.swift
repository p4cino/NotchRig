#if os(macOS)
  import AppKit
  import CoreGraphics
  import Foundation
  import ImageIO
  import Synchronization
  import Testing
  import UniformTypeIdentifiers

  @testable import PluginFileConverter

  struct AppleConversionEnginesSmokeTests {
    private func makeTempRoot() throws -> URL {
      let url = FileManager.default.temporaryDirectory
        .appending(component: "fc-apple-smoke-\(UUID().uuidString)", directoryHint: .isDirectory)
      try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
      return url
    }

    private func writeTinyPNG(to url: URL) throws {
      let colorSpace = CGColorSpaceCreateDeviceRGB()
      let ctx = try #require(
        CGContext(
          data: nil,
          width: 4,
          height: 4,
          bitsPerComponent: 8,
          bytesPerRow: 0,
          space: colorSpace,
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
      )
      ctx.setFillColor(red: 0.2, green: 0.6, blue: 0.9, alpha: 1.0)
      ctx.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
      let image = try #require(ctx.makeImage())
      let dest = try #require(
        CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
      )
      CGImageDestinationAddImage(dest, image, nil)
      #expect(CGImageDestinationFinalize(dest))
    }

    @Test func pngToJPGAndBackRoundTrip() async throws {
      let root = try makeTempRoot()
      defer { try? FileManager.default.removeItem(at: root) }
      let workspace = LocalOutputWorkspace(baseDirectory: root)
      defer { workspace.cleanup() }

      let engine = AppleImageConversionEngine()
      #expect(engine.supportedOutputFormats.contains(.png))
      #expect(engine.supportedOutputFormats.contains(.jpg))

      let srcPNG = root.appending(component: "tiny.png")
      try writeTinyPNG(to: srcPNG)

      let outJPG = try workspace.allocateOutputURL(for: "tiny.png", target: .jpg)
      try await engine.convert(input: srcPNG, to: .jpg, output: outJPG)
      let jpgSource = try #require(CGImageSourceCreateWithURL(outJPG as CFURL, nil))
      let jpgImage = try #require(CGImageSourceCreateImageAtIndex(jpgSource, 0, nil))
      #expect(jpgImage.width == 4)
      #expect(jpgImage.height == 4)

      let outPNG = try workspace.allocateOutputURL(for: "tiny.jpg", target: .png)
      try await engine.convert(input: outJPG, to: .png, output: outPNG)
      let pngSource = try #require(CGImageSourceCreateWithURL(outPNG as CFURL, nil))
      let pngImage = try #require(CGImageSourceCreateImageAtIndex(pngSource, 0, nil))
      #expect(pngImage.width == 4)
      #expect(pngImage.height == 4)
    }

    @Test func txtToPDFAndPDFToTXTRoundTrip() async throws {
      let root = try makeTempRoot()
      defer { try? FileManager.default.removeItem(at: root) }
      let workspace = LocalOutputWorkspace(baseDirectory: root)
      defer { workspace.cleanup() }

      let engine = AppleDocumentConversionEngine()
      let srcTXT = root.appending(component: "hello.txt")
      try Data("Notch Hub offline converter round-trip!".utf8).write(to: srcTXT)

      let outPDF = try workspace.allocateOutputURL(for: "hello.txt", target: .pdf)
      try await engine.convert(input: srcTXT, to: .pdf, output: outPDF, workspace: workspace)
      let pdfSize = try #require(workspace.outputByteCount(for: outPDF))
      #expect(pdfSize > 0)

      let outTXT = try workspace.allocateOutputURL(for: "hello.pdf", target: .txt)
      try await engine.convert(input: outPDF, to: .txt, output: outTXT, workspace: workspace)
      let extracted = try String(contentsOf: outTXT, encoding: .utf8)
      #expect(extracted.contains("Notch Hub offline converter"))
    }

    @Test func rtfToTXTRoundTrip() async throws {
      let root = try makeTempRoot()
      defer { try? FileManager.default.removeItem(at: root) }
      let workspace = LocalOutputWorkspace(baseDirectory: root)
      defer { workspace.cleanup() }

      let engine = AppleDocumentConversionEngine()
      let srcRTF = root.appending(component: "sample.rtf")
      let rtfContent = #"{\rtf1\ansi\deff0 Hello RTF World}"#
      try Data(rtfContent.utf8).write(to: srcRTF)

      let outTXT = try workspace.allocateOutputURL(for: "sample.rtf", target: .txt)
      try await engine.convert(input: srcRTF, to: .txt, output: outTXT, workspace: workspace)
      let extracted = try String(contentsOf: outTXT, encoding: .utf8)
      #expect(extracted.contains("Hello RTF World"))
    }

    // MARK: Decompression-bomb limits

    /// A PNG that is only a header: IHDR declares `width × height`, IDAT is an empty zlib stream.
    /// ImageIO reports the declared size without decoding, which is what the limit check reads.
    private func headerOnlyPNG(width: UInt32, height: UInt32) -> Data {
      func crc32(_ bytes: [UInt8]) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in bytes {
          crc ^= UInt32(byte)
          for _ in 0..<8 { crc = (crc & 1) != 0 ? 0xEDB8_8320 ^ (crc >> 1) : crc >> 1 }
        }
        return ~crc
      }
      func bigEndian(_ value: UInt32) -> [UInt8] {
        [
          UInt8(value >> 24), UInt8((value >> 16) & 0xFF), UInt8((value >> 8) & 0xFF),
          UInt8(value & 0xFF),
        ]
      }
      func chunk(_ type: String, _ body: [UInt8]) -> [UInt8] {
        let typeBytes = Array(type.utf8)
        return bigEndian(UInt32(body.count)) + typeBytes + body + bigEndian(crc32(typeBytes + body))
      }
      var bytes: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
      bytes += chunk("IHDR", bigEndian(width) + bigEndian(height) + [8, 2, 0, 0, 0])
      bytes += chunk("IDAT", [0x78, 0x9C, 0x03, 0x00, 0x00, 0x00, 0x00, 0x01])
      bytes += chunk("IEND", [])
      return Data(bytes)
    }

    /// A GIF with one 10 × 10 image descriptor: small enough to be harmless, with a declared size
    /// that a test can put above an artificially low limit.
    private func tinyGIF() -> Data {
      var bytes: [UInt8] = Array("GIF89a".utf8) + [10, 0, 10, 0, 0x80, 0, 0]
      bytes += [0, 0, 0, 255, 255, 255]
      bytes += [0x2C, 0, 0, 0, 0, 10, 0, 10, 0, 0, 2, 2, 0x44, 0x01, 0]
      bytes += [0x3B]
      return Data(bytes)
    }

    @Test func imageWithAnAbsurdDeclaredSizeIsRefusedBeforeDecoding() async throws {
      let root = try makeTempRoot()
      defer { try? FileManager.default.removeItem(at: root) }
      let workspace = LocalOutputWorkspace(baseDirectory: root)
      defer { workspace.cleanup() }

      // 70 000 px wide is over the 16 384 px side limit; the file itself is ~70 bytes.
      let bomb = root.appending(component: "bomb.png")
      try headerOnlyPNG(width: 70_000, height: 3).write(to: bomb)
      let output = try workspace.allocateOutputURL(for: "bomb.png", target: .jpg)

      let engine = AppleImageConversionEngine()
      await #expect(
        throws: ConversionError.imageTooLarge(
          name: "bomb.png", width: 70_000, height: 3, maximumDimension: 16_384,
          maximumPixels: 64_000_000)
      ) {
        try await engine.convert(input: bomb, to: .jpg, output: output)
      }
      // Nothing was written: the destination was never even created.
      #expect(workspace.outputByteCount(for: output) == nil)
    }

    @Test func imageLimitsAreInjectableAndApplyToRealFiles() async throws {
      let root = try makeTempRoot()
      defer { try? FileManager.default.removeItem(at: root) }
      let workspace = LocalOutputWorkspace(baseDirectory: root)
      defer { workspace.cleanup() }
      let source = root.appending(component: "tiny.png")
      try writeTinyPNG(to: source)  // 4 × 4
      let output = try workspace.allocateOutputURL(for: "tiny.png", target: .jpg)

      let strict = AppleImageConversionEngine(
        limits: ImageDimensionLimits(maximumDimension: 3, maximumPixels: 100))
      await #expect(throws: ConversionError.self) {
        try await strict.convert(input: source, to: .jpg, output: output)
      }

      let pixelStrict = AppleImageConversionEngine(
        limits: ImageDimensionLimits(maximumDimension: 100, maximumPixels: 15))
      await #expect(throws: ConversionError.self) {
        try await pixelStrict.convert(input: source, to: .jpg, output: output)
      }

      // At exactly the limit the same file converts.
      let exact = AppleImageConversionEngine(
        limits: ImageDimensionLimits(maximumDimension: 4, maximumPixels: 16))
      try await exact.convert(input: source, to: .jpg, output: output)
      #expect(try #require(workspace.outputByteCount(for: output)) > 0)
    }

    @Test func gifFrameAboveTheGIFLimitIsRefusedByBothEngines() async throws {
      let root = try makeTempRoot()
      defer { try? FileManager.default.removeItem(at: root) }
      let workspace = LocalOutputWorkspace(baseDirectory: root)
      defer { workspace.cleanup() }
      let gif = root.appending(component: "anim.gif")
      try tinyGIF().write(to: gif)
      let low = ImageDimensionLimits(maximumDimension: 8, maximumPixels: 64)

      // GIF -> MP4 (frames decoded one by one for AVAssetWriter).
      let mp4Output = try workspace.allocateOutputURL(for: "anim.gif", target: .mp4)
      let media = AppleMediaConversionEngine(gifLimits: low)
      await #expect(
        throws: ConversionError.imageTooLarge(
          name: "anim.gif", width: 10, height: 10, maximumDimension: 8, maximumPixels: 64)
      ) {
        try await media.convert(input: gif, to: .mp4, output: mp4Output, ffmpegPath: nil)
      }
      #expect(workspace.outputByteCount(for: mp4Output) == nil)

      // GIF -> still image (first frame) uses the GIF budget, not the still-image one.
      let pngOutput = try workspace.allocateOutputURL(for: "anim.gif", target: .png)
      let image = AppleImageConversionEngine(gifLimits: low)
      await #expect(throws: ConversionError.self) {
        try await image.convert(input: gif, to: .png, output: pngOutput)
      }
    }

    // MARK: TXT / RTF -> PDF

    @Test func textThatWouldMakeTooManyPagesIsRefused() async throws {
      let root = try makeTempRoot()
      defer { try? FileManager.default.removeItem(at: root) }
      let workspace = LocalOutputWorkspace(baseDirectory: root)
      defer { workspace.cleanup() }

      // ~400 lines is roughly nine US Letter pages at the converter's 11 pt layout.
      let long = root.appending(component: "long.txt")
      try Data((0..<400).map { "line \($0)" }.joined(separator: "\n").utf8).write(to: long)
      let output = try workspace.allocateOutputURL(for: "long.txt", target: .pdf)

      let engine = AppleDocumentConversionEngine(maximumPDFPages: 2)
      await #expect(throws: ConversionError.documentTooLong(name: "long.txt", maximumPages: 2)) {
        try await engine.convert(input: long, to: .pdf, output: output, workspace: workspace)
      }

      // The same limit still lets a one-page text through.
      let short = root.appending(component: "short.txt")
      try Data("one page".utf8).write(to: short)
      let shortOutput = try workspace.allocateOutputURL(for: "short.txt", target: .pdf)
      try await engine.convert(input: short, to: .pdf, output: shortOutput, workspace: workspace)
      #expect(try #require(workspace.outputByteCount(for: shortOutput)) > 0)
    }

    @MainActor
    @Test func rtfIsDecodedOffTheMainThreadAndAlsoPageLimited() async throws {
      let root = try makeTempRoot()
      defer { try? FileManager.default.removeItem(at: root) }
      let workspace = LocalOutputWorkspace(baseDirectory: root)
      defer { workspace.cleanup() }
      let rtf = root.appending(component: "doc.rtf")
      try Data(#"{\rtf1\ansi Hello}"#.utf8).write(to: rtf)

      // Control: the test body itself runs on the main thread.
      #expect(pthread_main_np() == 1)

      let observed = Mutex<[Bool]>([])
      let longText = (0..<400).map { "line \($0)" }.joined(separator: "\n")
      let engine = AppleDocumentConversionEngine(
        maximumPDFPages: 2,
        rtfDecoder: { _, _ in
          observed.withLock { $0.append(Thread.isMainThread) }
          return NSAttributedString(string: longText)
        }
      )

      let txtOutput = try workspace.allocateOutputURL(for: "doc.rtf", target: .txt)
      try await engine.convert(input: rtf, to: .txt, output: txtOutput, workspace: workspace)
      #expect(try String(contentsOf: txtOutput, encoding: .utf8) == longText)

      let pdfOutput = try workspace.allocateOutputURL(for: "doc.rtf", target: .pdf)
      await #expect(throws: ConversionError.documentTooLong(name: "doc.rtf", maximumPages: 2)) {
        try await engine.convert(input: rtf, to: .pdf, output: pdfOutput, workspace: workspace)
      }

      #expect(observed.withLock { $0 } == [false, false])
    }

    // MARK: Drag-out

    @Test func dragOutOffersOnlyCopyAndOnlyOutsideTheApp() {
      #expect(FileDragView.allowedOperations(for: .outsideApplication) == [.copy])
      #expect(!FileDragView.allowedOperations(for: .outsideApplication).contains(.link))
      #expect(!FileDragView.allowedOperations(for: .outsideApplication).contains(.move))
      #expect(FileDragView.allowedOperations(for: .withinApplication).isEmpty)
    }
  }
#endif
