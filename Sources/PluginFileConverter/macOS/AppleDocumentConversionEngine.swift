#if os(macOS)
  import AppKit
  import CoreGraphics
  import CoreText
  import Foundation
  import PDFKit

  /// Offline document conversion engine using `PDFKit`, `CoreText`, and `NSAttributedString`.
  ///
  /// Never uses WebKit and never loads HTML or external URLs. Raw inputs are read through
  /// `OutputWorkspace` (`O_NOFOLLOW`, `S_ISREG`, bounded size cap) and outputs are created
  /// atomically (`O_CREAT | O_EXCL | O_NOFOLLOW`, mode `0600`).
  struct AppleDocumentConversionEngine: DocumentConversionEngine {
    private static let pageRect = CGRect(x: 0, y: 0, width: 612, height: 792)  // US Letter
    private static let pageMargin: CGFloat = 54

    func convert(
      input: URL,
      to format: ConverterOutputFormat,
      output: URL,
      workspace: any OutputWorkspace
    ) async throws {
      try Task.checkCancellation()
      let ext = input.pathExtension.lowercased()

      switch (ext, format) {
      case ("pdf", .txt):
        let data = try await extractTextFromPDF(input: input, workspace: workspace)
        try workspace.writeNewOutputFile(data, to: output)

      case ("txt", .pdf), ("md", .pdf):
        let rawData = try workspace.readRegularFileData(
          at: input, maxBytes: LocalOutputWorkspace.maximumDocumentBytes)
        guard let text = String(data: rawData, encoding: .utf8) else {
          throw ConversionError.invalidTextEncoding(input.lastPathComponent)
        }
        let pdfData = try renderPlainTextToPDF(text)
        try workspace.writeNewOutputFile(pdfData, to: output)

      case ("rtf", .txt):
        let rawData = try workspace.readRegularFileData(
          at: input, maxBytes: LocalOutputWorkspace.maximumDocumentBytes)
        let textData = try await Self.extractRTFText(rawData, name: input.lastPathComponent)
        guard textData.count <= LocalOutputWorkspace.maximumDocumentBytes else {
          throw ConversionError.fileTooLarge(
            name: input.lastPathComponent, maxBytes: LocalOutputWorkspace.maximumDocumentBytes)
        }
        try workspace.writeNewOutputFile(textData, to: output)

      case ("rtf", .pdf):
        let rawData = try workspace.readRegularFileData(
          at: input, maxBytes: LocalOutputWorkspace.maximumDocumentBytes)
        let pdfData = try await Self.renderRTFToPDF(rawData, name: input.lastPathComponent)
        try workspace.writeNewOutputFile(pdfData, to: output)

      default:
        throw ConversionError.unsupportedConversion(from: ext, to: format)
      }
    }

    // MARK: PDF -> TXT

    private func extractTextFromPDF(input: URL, workspace: any OutputWorkspace) async throws -> Data
    {
      let pdfBytes = try workspace.readRegularFileData(
        at: input, maxBytes: LocalOutputWorkspace.maximumDocumentBytes)
      guard let document = PDFDocument(data: pdfBytes) else {
        throw ConversionError.conversionFailed(
          "Could not open PDF “\(input.lastPathComponent)”.")
      }
      if document.isLocked {
        throw ConversionError.lockedDocument(input.lastPathComponent)
      }

      let maxBytes = LocalOutputWorkspace.maximumDocumentBytes
      var result = Data()
      let separator = Data("\n\n".utf8)

      for pageIndex in 0..<document.pageCount {
        try Task.checkCancellation()
        guard let pageText = document.page(at: pageIndex)?.string, !pageText.isEmpty else {
          continue
        }
        let pageBytes = Data(pageText.utf8)
        if !result.isEmpty {
          guard result.count + separator.count <= maxBytes else {
            throw ConversionError.fileTooLarge(name: input.lastPathComponent, maxBytes: maxBytes)
          }
          result.append(separator)
        }
        guard result.count + pageBytes.count <= maxBytes else {
          throw ConversionError.fileTooLarge(name: input.lastPathComponent, maxBytes: maxBytes)
        }
        result.append(pageBytes)
      }
      return result
    }

    // MARK: TXT / MD / RTF -> PDF (CoreText, zero WebKit)

    private func renderPlainTextToPDF(_ text: String) throws -> Data {
      let font = CTFontCreateWithName("Helvetica" as CFString, 11, nil)
      let paragraph = NSMutableParagraphStyle()
      paragraph.lineBreakMode = .byWordWrapping
      paragraph.lineSpacing = 2.5

      let attributed = NSAttributedString(
        string: text,
        attributes: [
          .font: font,
          .foregroundColor: NSColor.black,
          .paragraphStyle: paragraph,
        ]
      )
      return try Self.renderAttributedStringToPDF(attributed)
    }

    private static func renderAttributedStringToPDF(_ attributed: NSAttributedString) throws -> Data
    {
      let outputData = NSMutableData()
      guard let consumer = CGDataConsumer(data: outputData) else {
        throw ConversionError.conversionFailed("Could not initialize PDF writer.")
      }

      var mediaBox = Self.pageRect
      guard let context = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
        throw ConversionError.conversionFailed("Could not create PDF drawing context.")
      }

      let textRect = Self.pageRect.insetBy(dx: Self.pageMargin, dy: Self.pageMargin)
      let path = CGPath(rect: textRect, transform: nil)
      let totalLength = attributed.length

      if totalLength == 0 {
        context.beginPDFPage(nil)
        context.endPDFPage()
        context.closePDF()
        return outputData as Data
      }

      let framesetter = CTFramesetterCreateWithAttributedString(attributed as CFAttributedString)
      var location = 0

      while location < totalLength {
        try Task.checkCancellation()
        context.beginPDFPage(nil)
        context.textMatrix = .identity

        let frame = CTFramesetterCreateFrame(
          framesetter, CFRange(location: location, length: 0), path, nil)
        CTFrameDraw(frame, context)
        context.endPDFPage()

        let visibleRange = CTFrameGetVisibleStringRange(frame)
        guard visibleRange.length > 0 else {
          // Guard against pathological attributes that lay out zero characters in the page rect.
          break
        }
        location += visibleRange.length
      }

      context.closePDF()
      return outputData as Data
    }

    @MainActor
    private static func extractRTFText(_ data: Data, name: String) throws -> Data {
      let attributed = try decodeRTF(data, name: name)
      return Data(attributed.string.utf8)
    }

    @MainActor
    private static func renderRTFToPDF(_ data: Data, name: String) throws -> Data {
      let attributed = try decodeRTF(data, name: name)
      return try renderAttributedStringToPDF(attributed)
    }

    @MainActor
    private static func decodeRTF(_ data: Data, name: String) throws -> NSAttributedString {
      do {
        return try NSAttributedString(
          data: data,
          options: [.documentType: NSAttributedString.DocumentType.rtf],
          documentAttributes: nil
        )
      } catch {
        throw ConversionError.conversionFailed("Could not parse RTF “\(name)”.")
      }
    }
  }
#endif
