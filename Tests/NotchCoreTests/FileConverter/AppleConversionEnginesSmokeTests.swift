#if os(macOS)
  import CoreGraphics
  import Foundation
  import ImageIO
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
  }
#endif
