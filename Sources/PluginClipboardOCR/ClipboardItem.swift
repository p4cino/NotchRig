import Foundation
import NotchSHA256

/// Filter chips shown above the clipboard history list.
enum ClipboardFilter: String, CaseIterable, Hashable, Sendable {
  case all
  case text
  case links
  case images
  case pinned

  var title: String {
    switch self {
    case .all: L10n.string("All")
    case .text: L10n.string("Text")
    case .links: L10n.string("Links")
    case .images: L10n.string("Images")
    case .pinned: L10n.string("Pinned")
    }
  }
}

/// Metadata and thumbnail stored inline for a captured image; full PNG bytes live on disk.
struct ClipboardImageInfo: Codable, Hashable, Sendable {
  let width: Int
  let height: Int
  let byteCount: Int
  let thumbnailPNG: Data
  var ocrText: String?

  init(
    width: Int,
    height: Int,
    byteCount: Int,
    thumbnailPNG: Data,
    ocrText: String? = nil
  ) {
    self.width = width
    self.height = height
    self.byteCount = byteCount
    self.thumbnailPNG = thumbnailPNG
    self.ocrText = ocrText
  }
}

/// Payload stored inside a single clipboard history entry.
enum ClipboardContent: Codable, Hashable, Sendable {
  case text(String)
  case link(URL)
  case image(ClipboardImageInfo)
}

/// A captured clipboard entry with deduplication hash, timestamp and pin state.
struct ClipboardItem: Identifiable, Codable, Hashable, Sendable {
  static let maxTextByteCount = 131_072
  private static let maxPreviewCharacters = 120

  let id: UUID
  var content: ClipboardContent
  let contentHash: String
  var capturedAt: Date
  var isPinned: Bool
  let sourceAppBundleID: String?

  init(
    id: UUID = UUID(),
    content: ClipboardContent,
    contentHash: String,
    capturedAt: Date,
    isPinned: Bool = false,
    sourceAppBundleID: String? = nil
  ) {
    self.id = id
    self.content = content
    self.contentHash = contentHash
    self.capturedAt = capturedAt
    self.isPinned = isPinned
    self.sourceAppBundleID = sourceAppBundleID
  }

  var previewText: String {
    switch content {
    case .text(let string):
      Self.singleLinePreview(of: string)
    case .link(let url):
      url.absoluteString
    case .image(let info):
      if let ocrText = info.ocrText,
        let firstLine = ocrText.split(whereSeparator: \.isNewline)
          .map({ $0.trimmingCharacters(in: .whitespaces) })
          .first(where: { !$0.isEmpty })
      {
        Self.truncatePreview(firstLine)
      } else {
        L10n.format("%1$@×%2$@ image", String(info.width), String(info.height))
      }
    }
  }

  var searchableText: String {
    switch content {
    case .text(let string):
      string
    case .link(let url):
      url.absoluteString
    case .image(let info):
      if let ocrText = info.ocrText, !ocrText.isEmpty {
        "\(ocrText) \(info.width)x\(info.height) image"
      } else {
        "\(info.width)x\(info.height) image"
      }
    }
  }

  var isImage: Bool {
    if case .image = content { return true }
    return false
  }

  var isLink: Bool {
    if case .link = content { return true }
    return false
  }

  static func isSafeWebURL(_ url: URL) -> Bool {
    guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
      return false
    }
    guard let host = url.host, !host.isEmpty else {
      return false
    }
    return true
  }

  static func classifyText(_ raw: String, maxBytes: Int = maxTextByteCount) -> ClipboardContent? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }

    if trimmed.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
      let url = URL(string: trimmed),
      isSafeWebURL(url)
    {
      return .link(url)
    }

    return .text(truncateUTF8(raw, maxBytes: max(0, maxBytes)))
  }

  static func hash(for content: ClipboardContent, rawImageData: Data? = nil) -> String {
    switch content {
    case .text(let string):
      NotchSHA256.hexDigest("text:\(string)")
    case .link(let url):
      NotchSHA256.hexDigest("link:\(url.absoluteString)")
    case .image(let info):
      NotchSHA256.hexDigest(Data("image:".utf8) + (rawImageData ?? info.thumbnailPNG))
    }
  }

  private static func singleLinePreview(of string: String) -> String {
    let collapsed = string.split(whereSeparator: { $0.isWhitespace || $0.isNewline })
      .joined(separator: " ")
    return truncatePreview(collapsed)
  }

  private static func truncatePreview(_ text: String) -> String {
    guard text.count > maxPreviewCharacters else { return text }
    let end = text.index(text.startIndex, offsetBy: maxPreviewCharacters - 1)
    return "\(text[..<end])…"
  }

  private static func truncateUTF8(_ string: String, maxBytes: Int) -> String {
    guard string.utf8.count > maxBytes else { return string }
    guard maxBytes > 0 else { return "" }

    var endIndex = string.startIndex
    var byteCount = 0

    for index in string.indices {
      let nextIndex = string.index(after: index)
      let chunkBytes = string[index..<nextIndex].utf8.count
      if byteCount + chunkBytes > maxBytes {
        break
      }
      byteCount += chunkBytes
      endIndex = nextIndex
    }

    if endIndex > string.startIndex {
      return String(string[..<endIndex])
    }

    var scalarEnd = string.unicodeScalars.startIndex
    var scalarBytes = 0
    for scalar in string.unicodeScalars {
      let count = scalar.utf8.count
      if scalarBytes + count > maxBytes {
        break
      }
      scalarBytes += count
      scalarEnd = string.unicodeScalars.index(after: scalarEnd)
    }
    return String(string.unicodeScalars[..<scalarEnd])
  }
}
