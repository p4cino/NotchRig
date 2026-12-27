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
    let cleanID = Self.sanitizeSingleLine(id, maxLength: Self.maxIDLength)
    let cleanBundleID = Self.normalizeBundleID(bundleID)
    let cleanAppName = Self.sanitizeSingleLine(appName, maxLength: Self.maxAppNameLength)
    let cleanTitle = Self.sanitizeSingleLine(title, maxLength: Self.maxTitleLength)
    let cleanBody = Self.sanitizeBody(body, maxLength: Self.maxBodyLength)

    self.id = cleanID
    self.bundleID = cleanBundleID
    self.appName =
      cleanAppName.isEmpty ? (cleanBundleID.isEmpty ? "App" : cleanBundleID) : cleanAppName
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
    sanitizeSingleLine(raw, maxLength: maxBundleIDLength).lowercased()
  }

  public nonisolated static func sanitizeSingleLine(_ raw: String, maxLength: Int) -> String {
    var result = ""
    result.reserveCapacity(min(raw.count, maxLength))
    var lastWasWhitespace = true

    for scalar in raw.unicodeScalars {
      if scalar.properties.generalCategory == .control
        || CharacterSet.whitespacesAndNewlines.contains(scalar)
      {
        if !lastWasWhitespace {
          result.append(" ")
          lastWasWhitespace = true
        }
      } else {
        result.unicodeScalars.append(scalar)
        lastWasWhitespace = false
      }
    }

    let trimmed = result.trimmingCharacters(in: .whitespacesAndNewlines)
    return capped(trimmed, maxLength: maxLength)
  }

  public nonisolated static func sanitizeBody(_ raw: String, maxLength: Int) -> String {
    var result = ""
    result.reserveCapacity(min(raw.count, maxLength))
    var previousWasWhitespace = true

    for scalar in raw.unicodeScalars {
      if scalar == "\n" || scalar == "\r" || scalar == "\t" {
        if !previousWasWhitespace {
          result.append(" ")
          previousWasWhitespace = true
        }
      } else if scalar.properties.generalCategory == .control {
        continue
      } else if CharacterSet.whitespaces.contains(scalar) {
        if !previousWasWhitespace {
          result.append(" ")
          previousWasWhitespace = true
        }
      } else {
        result.unicodeScalars.append(scalar)
        previousWasWhitespace = false
      }
    }

    let trimmed = result.trimmingCharacters(in: .whitespacesAndNewlines)
    return capped(trimmed, maxLength: maxLength)
  }

  private nonisolated static func capped(_ string: String, maxLength: Int) -> String {
    guard maxLength > 0, string.count > maxLength else {
      return maxLength <= 0 ? "" : string
    }
    return String(string.prefix(maxLength)).trimmingCharacters(in: .whitespacesAndNewlines)
  }
}
