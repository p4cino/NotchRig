import Foundation

/// Strictly validates shareable URLs returned by cloud providers before displaying or opening them.
public enum CloudUploadShareURLValidator {
  /// Accepts only `https://` URLs on the provider's exact expected host with no trailing dot,
  /// no user/password, no explicit port, and no control characters or whitespace.
  public static func validate(_ raw: String, for provider: CloudProviderID) -> URL? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed == raw else { return nil }
    guard
      trimmed.unicodeScalars.allSatisfy({ scalar in
        if scalar.properties.generalCategory == .control
          || scalar.properties.generalCategory == .format
          || scalar.properties.isWhitespace
        {
          return false
        }
        return true
      })
    else { return nil }

    guard
      let components = URLComponents(string: trimmed),
      components.scheme?.lowercased() == "https",
      let host = components.host?.lowercased(),
      !host.hasSuffix("."),
      provider.allowedShareHosts.contains(host),
      components.user == nil,
      components.password == nil,
      components.port == nil,
      let url = components.url
    else { return nil }

    return url
  }

  /// Builds a validated Google Drive share URL from a strictly anchored Drive file ID.
  public static func googleDriveFallbackURL(fileID: String) -> URL? {
    guard !fileID.isEmpty, fileID.count <= 256 else { return nil }
    let isSafeID = fileID.utf8.allSatisfy { byte in
      (byte >= 0x41 && byte <= 0x5A)  // A-Z
        || (byte >= 0x61 && byte <= 0x7A)  // a-z
        || (byte >= 0x30 && byte <= 0x39)  // 0-9
        || byte == 0x5F  // _
        || byte == 0x2D  // -
    }
    guard isSafeID else { return nil }
    return validate("https://drive.google.com/file/d/\(fileID)/view", for: .googleDrive)
  }
}

/// Validates and sanitizes filenames and headers for upload requests.
public enum CloudUploadHeaderEncoder {
  /// Removes control/format/bidi characters, path separators, quotes, and rejects `..`.
  public static func sanitizedFileName(_ rawName: String) throws -> String {
    guard !rawName.isEmpty, rawName != ".", rawName != ".." else {
      throw CloudUploadError.invalidFileName
    }
    guard !rawName.contains("/"), !rawName.contains("\\"), !rawName.contains("..") else {
      throw CloudUploadError.invalidFileName
    }
    var scalars = String.UnicodeScalarView()
    for scalar in rawName.unicodeScalars {
      if scalar == "\"" || scalar == "\r" || scalar == "\n" || scalar == "\0" {
        continue
      }
      switch scalar.properties.generalCategory {
      case .control, .format:
        continue
      default:
        scalars.append(scalar)
      }
    }
    let cleaned = String(scalars).trimmingCharacters(in: .whitespaces)
    guard !cleaned.isEmpty, cleaned != ".", cleaned != ".." else {
      throw CloudUploadError.invalidFileName
    }
    return cleaned
  }

  /// Encodes a JSON value into strict ASCII using `\uXXXX` escapes (including UTF-16 surrogate
  /// pairs for astral code points like emoji) as required by Dropbox's `Dropbox-API-Arg` header.
  public static func escapeNonASCIIForHTTPHeader(_ json: String) -> String {
    var result = String()
    result.reserveCapacity(json.utf8.count)
    for scalar in json.unicodeScalars {
      if scalar.value >= 0x20 && scalar.value <= 0x7E {
        result.unicodeScalars.append(scalar)
      } else {
        for unit in scalar.utf16 {
          result += String(format: "\\u%04x", unit)
        }
      }
    }
    return result
  }
}

extension String {
  /// Removes invisible formatting, bidi overrides, and control characters BEFORE secret redaction
  /// so splitting a token with zero-width characters cannot leak fragments.
  var cloudUploadSanitized: String {
    var scalars = String.UnicodeScalarView()
    for scalar in unicodeScalars {
      switch scalar.properties.generalCategory {
      case .control where scalar != "\n" && scalar != "\t": continue
      case .format: continue
      default: scalars.append(scalar)
      }
    }
    return String(scalars)
  }

  /// Redacts the exact token and any `Bearer <token>` header fragments.
  func cloudUploadRedacting(secret: String) -> String {
    var text = self
    if !secret.isEmpty {
      text = text.replacingOccurrences(of: secret, with: "•••")
    }
    if let regex = try? NSRegularExpression(
      pattern: "(?i)bearer\\s+[A-Za-z0-9._~+/=-]+",
      options: []
    ) {
      let range = NSRange(text.startIndex..., in: text)
      text = regex.stringByReplacingMatches(
        in: text, options: [], range: range, withTemplate: "Bearer •••")
    }
    return text
  }

  func cloudUploadTruncated(to limit: Int) -> String {
    guard let end = index(startIndex, offsetBy: limit, limitedBy: endIndex), end < endIndex else {
      return self
    }
    return self[..<end] + "…"
  }
}
