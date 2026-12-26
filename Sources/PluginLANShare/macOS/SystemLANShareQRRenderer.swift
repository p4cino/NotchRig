#if os(macOS)
  import CoreGraphics
  import CoreImage
  import CoreImage.CIFilterBuiltins
  import Foundation
  import ImageIO
  import UniformTypeIdentifiers

  /// Renders offline QR codes via Core Image (`CIQRCodeGenerator`) with a crisp quiet zone.
  struct SystemLANShareQRRenderer: LANShareQRRenderer {
    private let scale: CGFloat = 10
    private let quietZoneModules: CGFloat = 2

    func renderPNG(for text: String) -> Data? {
      let filter = CIFilter.qrCodeGenerator()
      filter.message = Data(text.utf8)
      filter.correctionLevel = "M"

      guard let output = filter.outputImage else { return nil }
      let scaled = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
      let pad = quietZoneModules * scale
      let targetExtent = scaled.extent.insetBy(dx: -pad, dy: -pad).integral

      let whiteBackground = CIImage(color: .white).cropped(to: targetExtent)
      let composited = scaled.composited(over: whiteBackground)

      let context = CIContext(options: [.useSoftwareRenderer: false])
      guard let cgImage = context.createCGImage(composited, from: targetExtent) else {
        return nil
      }

      let data = NSMutableData()
      guard
        let destination = CGImageDestinationCreateWithData(
          data,
          UTType.png.identifier as CFString,
          1,
          nil
        )
      else {
        return nil
      }
      CGImageDestinationAddImage(destination, cgImage, nil)
      guard CGImageDestinationFinalize(destination) else {
        return nil
      }
      return data as Data
    }
  }
#endif
