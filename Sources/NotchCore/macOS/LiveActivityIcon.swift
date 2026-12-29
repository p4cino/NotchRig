#if os(macOS)
  import CoreGraphics
  import Foundation
  import ImageIO
  import SwiftUI

  /// Decodes compact Live Activity thumbnails off the main actor with strict size bounds.
  enum LiveActivityThumbnailDecoder {
    static let maximumBytes = 24 * 1024 * 1024
    static let maximumDimension = 16_384
    static let maximumPixels: Int64 = 64_000_000

    /// Validates encoded dimensions before requesting a scaled thumbnail from ImageIO.
    @concurrent nonisolated static func decode(
      data: Data,
      maximumPixels: CGFloat
    ) async -> CGImage? {
      guard !data.isEmpty, data.count <= maximumBytes, maximumPixels.isFinite, maximumPixels > 0
      else { return nil }

      let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
      guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions) else {
        return nil
      }

      guard
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
        let width = properties[kCGImagePropertyPixelWidth] as? Int,
        let height = properties[kCGImagePropertyPixelHeight] as? Int,
        (1...Self.maximumDimension).contains(width),
        (1...Self.maximumDimension).contains(height),
        Int64(width) * Int64(height) <= Self.maximumPixels
      else {
        return nil
      }

      let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: ceil(maximumPixels),
        kCGImageSourceShouldCacheImmediately: true,
      ]
      return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
  }

  /// Bounded LRU cache of decoded Live Activity thumbnails and failed decodes.
  @MainActor
  final class LiveActivityThumbnailCache {
    struct Key: Hashable {
      let data: Data
      let maxPixels: Int
    }

    enum Entry {
      case image(CGImage)
      case failed
    }

    static let shared = LiveActivityThumbnailCache()

    private let capacity: Int
    private var entries: [Key: Entry] = [:]
    /// Least recently used first.
    private var order: [Key] = []

    init(capacity: Int = 8) {
      self.capacity = max(0, capacity)
    }

    /// Read-only lookup safe to call from SwiftUI `body`.
    func entry(for key: Key) -> Entry? {
      entries[key]
    }

    /// Marks an existing entry as most recently used.
    func touch(_ key: Key) {
      guard entries[key] != nil else { return }
      order.removeAll { $0 == key }
      order.append(key)
    }

    /// Stores an entry and evicts the least recently used entry if over capacity.
    func store(_ entry: Entry, for key: Key) {
      guard capacity > 0 else { return }
      entries[key] = entry
      order.removeAll { $0 == key }
      order.append(key)
      while order.count > capacity {
        let evicted = order.removeFirst()
        entries.removeValue(forKey: evicted)
      }
    }
  }

  /// Renders a Live Activity's decoded thumbnail when available, falling back to its SF Symbol.
  struct LiveActivityIcon: View {
    let systemImage: String
    let thumbnailData: Data?
    let title: String
    var size: CGFloat = 16
    var cornerRadius: CGFloat = 4
    var isAccessibilityHidden = false

    @Environment(\.displayScale) private var displayScale
    @State private var decodedKey: LiveActivityThumbnailCache.Key?
    @State private var decodedImage: CGImage?

    private var targetPixels: Int {
      max(1, Int(ceil(size * displayScale)))
    }

    private var currentKey: LiveActivityThumbnailCache.Key? {
      thumbnailData.map { LiveActivityThumbnailCache.Key(data: $0, maxPixels: targetPixels) }
    }

    private var resolvedImage: CGImage? {
      guard let currentKey else { return nil }
      if let entry = LiveActivityThumbnailCache.shared.entry(for: currentKey) {
        return switch entry {
        case .image(let image): image
        case .failed: nil
        }
      }
      return decodedKey == currentKey ? decodedImage : nil
    }

    var body: some View {
      Group {
        if let resolvedImage {
          Image(decorative: resolvedImage, scale: displayScale)
            .resizable()
            .scaledToFill()
            .frame(width: size, height: size)
            .clipShape(.rect(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
              RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(.white.opacity(0.18), lineWidth: 0.5)
            )
            .accessibilityLabel(title)
            .accessibilityHidden(isAccessibilityHidden)
        } else {
          Image(systemName: systemImage)
            .accessibilityLabel(title)
            .accessibilityHidden(isAccessibilityHidden)
        }
      }
      .task(id: currentKey) {
        await loadThumbnail(for: currentKey)
      }
    }

    private func loadThumbnail(for key: LiveActivityThumbnailCache.Key?) async {
      guard let key else {
        decodedKey = nil
        decodedImage = nil
        return
      }
      if let cached = LiveActivityThumbnailCache.shared.entry(for: key) {
        LiveActivityThumbnailCache.shared.touch(key)
        decodedKey = key
        decodedImage =
          switch cached {
          case .image(let image): image
          case .failed: nil
          }
        return
      }
      let decoded = await LiveActivityThumbnailDecoder.decode(
        data: key.data,
        maximumPixels: CGFloat(key.maxPixels)
      )
      guard !Task.isCancelled else { return }
      if let decoded {
        LiveActivityThumbnailCache.shared.store(.image(decoded), for: key)
      } else {
        LiveActivityThumbnailCache.shared.store(.failed, for: key)
      }
      decodedKey = key
      decodedImage = decoded
    }
  }
#endif
