import Foundation

/// A single notification accepted into the notch queue, with sanitized display fields.
public struct NotificationItem: Identifiable, Hashable, Codable, Sendable {
  public static let maxIDLength = 128
  public static let maxBundleIDLength = 160
  public static let maxAppNameLength = 80
  public static let maxTitleLength = 160
  public static let maxBodyLength = 500

  public let id: String
  public let bundleID: String
  public let appName: String
  public let title: String
  public let body: String
  public let receivedAt: Date
  public var isRead: Bool

  public init(
    id: String,
    bundleID: String,
    appName: String,
    title: String,
    body: String,
    receivedAt: Date,
    isRead: Bool = false
  ) {
    let cleanID = Self.sanitizeSingleLine(id, maxLength: Self.maxIDLength, allowZWJ: false)
    let cleanBundleID = Self.normalizeBundleID(bundleID)
    let cleanAppName = Self.sanitizeSingleLine(
      appName, maxLength: Self.maxAppNameLength, allowZWJ: true)
    let cleanTitle = Self.sanitizeSingleLine(title, maxLength: Self.maxTitleLength, allowZWJ: true)
    let cleanBody = Self.sanitizeBody(body, maxLength: Self.maxBodyLength)

    self.id = cleanID
    self.bundleID = cleanBundleID
    let fallbackAppName =
      cleanBundleID.isEmpty ? "App" : Self.capped(cleanBundleID, maxLength: Self.maxAppNameLength)
    self.appName = cleanAppName.isEmpty ? fallbackAppName : cleanAppName
    self.title = cleanTitle.isEmpty ? "Notification" : cleanTitle
    self.body = cleanBody
    self.receivedAt = receivedAt
    self.isRead = isRead
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      id: try container.decode(String.self, forKey: .id),
      bundleID: try container.decode(String.self, forKey: .bundleID),
      appName: try container.decode(String.self, forKey: .appName),
      title: try container.decode(String.self, forKey: .title),
      body: try container.decode(String.self, forKey: .body),
      receivedAt: try container.decode(Date.self, forKey: .receivedAt),
      isRead: try container.decodeIfPresent(Bool.self, forKey: .isRead) ?? false
    )
  }

  public nonisolated static func normalizeBundleID(_ raw: String) -> String {
    guard maxBundleIDLength > 0 else { return "" }
    var result = ""
    result.reserveCapacity(min(raw.count, maxBundleIDLength))
    var emittedScalars = 0

    for scalar in raw.unicodeScalars {
      if emittedScalars >= maxBundleIDLength {
        break
      }
      if isControlOrFormat(scalar, allowZWJ: false) || isCollapsibleWhitespace(scalar) {
        continue
      }
      result.unicodeScalars.append(scalar)
      emittedScalars += 1
    }

    return capped(result.lowercased(), maxLength: maxBundleIDLength)
  }

  public nonisolated static func sanitizeSingleLine(
    _ raw: String,
    maxLength: Int,
    allowZWJ: Bool = true
  ) -> String {
    guard maxLength > 0 else { return "" }
    var result = ""
    result.reserveCapacity(min(raw.count, maxLength))
    var lastWasWhitespace = true
    var emittedScalars = 0

    for scalar in raw.unicodeScalars {
      if isCollapsibleWhitespace(scalar) {
        if !lastWasWhitespace {
          if emittedScalars >= maxLength {
            break
          }
          result.append(" ")
          emittedScalars += 1
          lastWasWhitespace = true
        }
      } else if isControlOrFormat(scalar, allowZWJ: allowZWJ) {
        continue
      } else {
        if emittedScalars >= maxLength {
          break
        }
        result.unicodeScalars.append(scalar)
        emittedScalars += 1
        lastWasWhitespace = false
      }
    }

    let trimmed = result.trimmingCharacters(in: .whitespacesAndNewlines)
    return capped(trimmed, maxLength: maxLength)
  }

  public nonisolated static func sanitizeBody(_ raw: String, maxLength: Int) -> String {
    sanitizeSingleLine(raw, maxLength: maxLength, allowZWJ: true)
  }

  private nonisolated static func isControlOrFormat(
    _ scalar: Unicode.Scalar,
    allowZWJ: Bool
  ) -> Bool {
    if allowZWJ && scalar.value == 0x200D {
      return false
    }
    let category = scalar.properties.generalCategory
    return category == .control || category == .format
  }

  private nonisolated static func isCollapsibleWhitespace(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.value {
    case 0x0009, 0x000A, 0x000B, 0x000C, 0x000D, 0x0020, 0x0085:
      return true
    default:
      let category = scalar.properties.generalCategory
      return category == .spaceSeparator || category == .lineSeparator
        || category == .paragraphSeparator
    }
  }

  private nonisolated static func capped(_ string: String, maxLength: Int) -> String {
    guard maxLength > 0, string.count > maxLength else {
      return maxLength <= 0 ? "" : string
    }
    return String(string.prefix(maxLength)).trimmingCharacters(in: .whitespacesAndNewlines)
  }
}
