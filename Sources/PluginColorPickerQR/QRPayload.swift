import Foundation

/// A validated QR URL that is safe to offer behind an explicit user Open button.
///
/// Mirrors `PluginBookmarks`' strict validation: `http` or `https` only, non-empty host,
/// no credentials, no backslashes/whitespace/control/format scalars, no percent-encoded
/// CRLF or NUL characters, and bounded length.
public struct ValidatedQRURL: Hashable, Sendable {
  public enum Failure: Error, Equatable, Sendable {
    case empty
    case tooLong
    case malformed
    case unsupportedScheme
    case credentials
  }

  public static let maximumLength = 8192
  private static let allowedSchemes: Set<String> = ["http", "https"]

  public let string: String
  public let url: URL

  public var displayHost: String {
    let host = url.host(percentEncoded: false) ?? ""
    return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
  }

  /// True when the host contains non-ASCII characters (potential IDN homograph).
  public var isNonASCIIHost: Bool {
    let host = url.host(percentEncoded: false) ?? ""
    return host.unicodeScalars.contains { !$0.isASCII }
  }

  /// ASCII/punycode host for unambiguous verification before opening.
  public var asciiHost: String {
    let host = url.host(percentEncoded: true) ?? ""
    return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
  }

  public static func validate(_ raw: String) throws(Failure) -> ValidatedQRURL {
    let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { throw .empty }
    guard text.count <= maximumLength else { throw .tooLong }
    for scalar in text.unicodeScalars where isForbidden(scalar) {
      throw .malformed
    }
    if containsEncodedControl(text) {
      throw .malformed
    }
    guard var components = URLComponents(string: text),
      let scheme = components.scheme?.lowercased()
    else {
      throw leadingScheme(of: text).map {
        allowedSchemes.contains($0) ? .malformed : .unsupportedScheme
      } ?? .malformed
    }
    guard allowedSchemes.contains(scheme) else { throw .unsupportedScheme }
    guard let host = components.host, !host.isEmpty else { throw .malformed }
    guard components.user == nil, components.password == nil else { throw .credentials }
    if let port = components.port, !(1...65535).contains(port) { throw .malformed }
    components.scheme = scheme
    guard let url = components.url else { throw .malformed }
    guard url.user == nil, url.password == nil else { throw .credentials }
    return ValidatedQRURL(string: text, url: url)
  }

  private static func containsEncodedControl(_ text: String) -> Bool {
    let utf8 = Array(text.utf8)
    var index = 0
    while index + 2 < utf8.count {
      if utf8[index] == UInt8(ascii: "%"),
        let high = hexNibble(utf8[index + 1]),
        let low = hexNibble(utf8[index + 2])
      {
        let byte = (high << 4) | low
        if byte < 0x20 || byte == 0x7F {
          return true
        }
        index += 3
      } else {
        index += 1
      }
    }
    return false
  }

  private static func hexNibble(_ byte: UInt8) -> UInt8? {
    switch byte {
    case UInt8(ascii: "0")...UInt8(ascii: "9"): byte - UInt8(ascii: "0")
    case UInt8(ascii: "a")...UInt8(ascii: "f"): byte - UInt8(ascii: "a") + 10
    case UInt8(ascii: "A")...UInt8(ascii: "F"): byte - UInt8(ascii: "A") + 10
    default: nil
    }
  }

  private static func leadingScheme(of text: String) -> String? {
    guard let colon = text.firstIndex(of: ":") else { return nil }
    let name = text[..<colon]
    guard let first = name.first, first.isASCII, first.isLetter,
      name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "+-.".contains($0)) })
    else { return nil }
    return name.lowercased()
  }

  private static func isForbidden(_ scalar: Unicode.Scalar) -> Bool {
    if scalar == "\\" { return true }
    if scalar.properties.isWhitespace { return true }
    switch scalar.properties.generalCategory {
    case .control, .format, .lineSeparator, .paragraphSeparator: return true
    default: return false
    }
  }
}

/// Classification of a decoded QR payload.
public enum QRPayloadKind: Equatable, Sendable {
  case safeURL(ValidatedQRURL)
  case plainText(String)
}

/// Classifies decoded QR strings strictly without ever auto-opening them.
public enum QRPayload {
  public static let maxDisplayLength = 8192

  public static func classify(_ raw: String) -> QRPayloadKind {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if let validated = try? ValidatedQRURL.validate(trimmed) {
      return .safeURL(validated)
    }
    return .plainText(String(raw.prefix(maxDisplayLength)))
  }
}

/// One QR code detected on screen.
public struct QRScanResult: Identifiable, Equatable, Sendable {
  public let id: UUID
  public let rawPayload: String
  public let kind: QRPayloadKind
  public let scannedAt: Date
  public let wasTruncated: Bool

  public init(id: UUID = UUID(), rawPayload: String, scannedAt: Date) {
    self.id = id
    self.scannedAt = scannedAt
    if rawPayload.count > QRPayload.maxDisplayLength {
      let capped = String(rawPayload.prefix(QRPayload.maxDisplayLength))
      self.rawPayload = capped
      self.wasTruncated = true
      self.kind = .plainText(capped)
    } else {
      self.rawPayload = rawPayload
      self.wasTruncated = false
      self.kind = QRPayload.classify(rawPayload)
    }
  }

  public var safeURL: ValidatedQRURL? {
    if case .safeURL(let validated) = kind { return validated }
    return nil
  }
}
