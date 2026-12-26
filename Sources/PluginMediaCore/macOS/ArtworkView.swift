#if os(macOS)
  import ImageIO
  import SwiftUI

  /// The cover of a track, or a placeholder while there is none.
  struct ArtworkView: View {
    let data: Data?
    let size: CGFloat

    @Environment(\.displayScale) private var displayScale
    @State private var image: CGImage?

    var body: some View {
      ZStack {
        if let image {
          Image(decorative: image, scale: displayScale)
            .resizable()
            .scaledToFill()
        } else {
          Rectangle().fill(.quaternary)
          Image(systemName: "music.note")
            .font(.system(size: size / 3))
            .foregroundStyle(.secondary)
        }
      }
      .frame(width: size, height: size)
      .clipShape(.rect(cornerRadius: 10))
      .accessibilityHidden(true)
      .task(id: data) {
        guard let data else {
          image = nil
          return
        }
        let thumbnail = await Self.thumbnail(of: data, maximumPixels: size * displayScale)
        if !Task.isCancelled {
          image = thumbnail
        }
      }
    }

    /// Decodes off the main actor. Covers can be several thousand pixels wide.
    @concurrent
    private nonisolated static func thumbnail(
      of data: Data,
      maximumPixels: CGFloat
    ) async -> CGImage? {
      let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: maximumPixels,
      ]
      guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
      return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
  }
#endif
