import Foundation

/// Protocol-level limits enforced across parsing, routing, and streaming.
public enum LANShareHTTPConstants {
  /// Maximum allowed HTTP request header block size, inclusive of the trailing `\r\n\r\n`.
  public static let maxHeaderBytes = 8192
  /// Maximum bytes read from the pinned file descriptor and buffered per send step.
  public static let chunkSizeBytes = 65_536
  /// Maximum simultaneous TCP connections accepted by the local share listener.
  public static let maxConcurrentConnections = 4
  /// Fixed total deadline for a client to finish sending request headers.
  public static let requestReadTimeout: Duration = .seconds(5)
  /// Maximum time a single outbound chunk send may stall before closing the connection.
  public static let writeStallTimeout: Duration = .seconds(30)
}

public struct LANShareHTTPRequest: Equatable, Sendable {
  public let method: String
  public let target: String
  public let version: String
  /// Header names lowercased.
  public let headers: [String: String]

  public init(method: String, target: String, version: String, headers: [String: String]) {
    self.method = method
    self.target = target
    self.version = version
    self.headers = headers
  }
}

public enum LANShareHTTPParseResult: Equatable, Sendable {
  case incomplete
  case request(LANShareHTTPRequest)
  case headersTooLarge
  case badRequest(String)
}

/// Strict, incremental HTTP/1.1 request parser hardened against smuggling and oversized headers.
public enum LANShareHTTPParser {
  private static let terminator: [UInt8] = [0x0D, 0x0A, 0x0D, 0x0A]  // \r\n\r\n

  public static func parse(
    _ buffer: Data,
    maxHeaderBytes: Int = LANShareHTTPConstants.maxHeaderBytes
  ) -> LANShareHTTPParseResult {
    let bytes = [UInt8](buffer)

    guard let terminatorStart = findTerminator(in: bytes) else {
      if bytes.count >= maxHeaderBytes {
        return .headersTooLarge
      }
      return .incomplete
    }

    let headerEnd = terminatorStart + terminator.count
    if headerEnd > maxHeaderBytes {
      return .headersTooLarge
    }

    // Reject pipelined bytes or unexpected request bodies after the header terminator.
    if headerEnd < bytes.count {
      return .badRequest("unexpected trailing data")
    }

    let headerBytes = Array(bytes[..<terminatorStart])
    guard let lines = splitStrictCRLF(headerBytes), let requestLine = lines.first else {
      return .badRequest("malformed line endings")
    }

    guard let (method, target, version) = parseRequestLine(requestLine) else {
      return .badRequest("invalid request line")
    }

    // Reject HTTP/1.0 so every request must carry a validated Host header.
    guard version == "HTTP/1.1" else {
      return .badRequest("unsupported HTTP version")
    }

    guard let headers = parseHeaders(lines.dropFirst()) else {
      return .badRequest("invalid headers")
    }

    // Reject missing Host (RFC 9112) and unsupported/smuggling-prone headers.
    guard let host = headers["host"], !host.isEmpty else {
      return .badRequest("missing host header")
    }
    if headers["transfer-encoding"] != nil {
      return .badRequest("transfer-encoding not allowed")
    }
    if headers["expect"] != nil {
      return .badRequest("expect header not allowed")
    }
    if let contentLength = headers["content-length"], contentLength != "0" {
      return .badRequest("non-zero or malformed content-length")
    }

    return .request(
      LANShareHTTPRequest(method: method, target: target, version: version, headers: headers)
    )
  }

  private static func findTerminator(in bytes: [UInt8]) -> Int? {
    guard bytes.count >= terminator.count else { return nil }
    let limit = bytes.count - terminator.count
    var index = 0
    while index <= limit {
      if bytes[index] == 0x0D
        && bytes[index + 1] == 0x0A
        && bytes[index + 2] == 0x0D
        && bytes[index + 3] == 0x0A
      {
        return index
      }
      index += 1
    }
    return nil
  }

  /// Splits strictly on CRLF and rejects NUL, bare CR, bare LF, and disallowed control bytes.
  private static func splitStrictCRLF(_ bytes: [UInt8]) -> [String]? {
    var lines: [String] = []
    var start = 0
    var index = 0

    while index < bytes.count {
      let byte = bytes[index]
      if byte == 0x00 || byte == 0x0A || byte == 0x7F {
        return nil
      }
      if byte == 0x0D {
        guard index + 1 < bytes.count, bytes[index + 1] == 0x0A else {
          return nil
        }
        guard let line = String(bytes: bytes[start..<index], encoding: .ascii) else {
          return nil
        }
        lines.append(line)
        index += 2
        start = index
        continue
      }
      // Allow printable ASCII and HTAB (0x09) inside header values; reject other controls and
      // non-ASCII bytes.
      if (byte < 0x20 && byte != 0x09) || byte > 0x7E {
        return nil
      }
      index += 1
    }

    guard let lastLine = String(bytes: bytes[start..<bytes.count], encoding: .ascii) else {
      return nil
    }
    lines.append(lastLine)
    return lines
  }

  /// Strictly parses `<METHOD> <TARGET> <VERSION>` separated by single ASCII SP (`0x20`).
  private static func parseRequestLine(_ line: String) -> (String, String, String)? {
    let parts = line.split(separator: " ", omittingEmptySubsequences: false)
    guard parts.count == 3 else { return nil }

    let method = String(parts[0])
    let target = String(parts[1])
    let version = String(parts[2])

    guard !method.isEmpty, method.utf8.allSatisfy({ $0 >= 0x41 && $0 <= 0x5A }) else {
      return nil
    }
    guard !target.isEmpty,
      target.utf8.allSatisfy({ $0 > 0x20 && $0 < 0x7F })
    else {
      return nil
    }
    guard version == "HTTP/1.1" || version == "HTTP/1.0" else {
      return nil
    }
    return (method, target, version)
  }

  private static func parseHeaders(_ lines: ArraySlice<String>) -> [String: String]? {
    var headers: [String: String] = [:]
    for line in lines {
      // Reject empty lines or obsolete line folding (leading SP or HTAB).
      guard let firstByte = line.utf8.first, firstByte != 0x20, firstByte != 0x09 else {
        return nil
      }
      guard let colonIndex = line.firstIndex(of: ":") else {
        return nil
      }
      let rawName = String(line[..<colonIndex])
      // Disallow whitespace before ":" and require RFC 9110 tchar header names.
      guard !rawName.isEmpty, rawName.utf8.allSatisfy(isTokenChar) else {
        return nil
      }
      let lowerName = rawName.lowercased()
      // Duplicate Host or Content-Length headers are rejected outright.
      if lowerName == "host" || lowerName == "content-length", headers[lowerName] != nil {
        return nil
      }

      let rawValue = line[line.index(after: colonIndex)...]
      let trimmedValue = trimOWS(rawValue)
      if let existing = headers[lowerName] {
        headers[lowerName] = "\(existing), \(trimmedValue)"
      } else {
        headers[lowerName] = trimmedValue
      }
    }
    return headers
  }

  private static func trimOWS(_ slice: Substring) -> String {
    var start = slice.startIndex
    var end = slice.endIndex
    while start < end, slice[start] == " " || slice[start] == "\t" {
      start = slice.index(after: start)
    }
    while end > start {
      let prev = slice.index(before: end)
      if slice[prev] == " " || slice[prev] == "\t" {
        end = prev
      } else {
        break
      }
    }
    return String(slice[start..<end])
  }

  private static func isTokenChar(_ byte: UInt8) -> Bool {
    if (byte >= 0x41 && byte <= 0x5A)
      || (byte >= 0x61 && byte <= 0x7A)
      || (byte >= 0x30 && byte <= 0x39)
    {
      return true
    }
    switch byte {
    case 0x21, 0x23, 0x24, 0x25, 0x26, 0x27, 0x2A, 0x2B, 0x2D, 0x2E,
      0x5E, 0x5F, 0x60, 0x7C, 0x7E:
      return true
    default:
      return false
    }
  }
}

/// Sanitizes untrusted filenames and builds RFC 6266 / RFC 5987 `Content-Disposition` headers.
public enum LANShareHeaderSanitizer {
  public static let fallbackFilename = "download"
  public static let maxFilenameUTF8Bytes = 180
  private static let maxPreservedExtensionUTF8Bytes = 32

  /// Strips path separators, CR/LF, quotes, backslashes, semicolons, control characters, Unicode
  /// bidi overrides, and leading dots, truncating on Unicode scalar boundaries while preserving
  /// safe extensions.
  public static func sanitizeFilename(_ raw: String) -> String {
    // Drop any directory prefix before filtering individual characters.
    let lastSegment =
      raw.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init)
      ?? ""

    var cleaned = ""
    cleaned.unicodeScalars.reserveCapacity(lastSegment.unicodeScalars.count)
    for scalar in lastSegment.unicodeScalars where !isForbiddenScalar(scalar) {
      cleaned.unicodeScalars.append(scalar)
    }

    let trimmed = cleaned.trimmingCharacters(in: .whitespaces)
    let (rawStem, rawExt) = splitStemAndExtension(trimmed)
    let stem = rawStem.drop(while: { $0 == "." || $0 == " " })
    let ext = rawExt

    let safeStem = stem.isEmpty ? fallbackFilename : String(stem)
    let combined = ext.isEmpty ? safeStem : "\(safeStem).\(ext)"
    return truncatePreservingExtension(combined, maxBytes: maxFilenameUTF8Bytes)
  }

  /// Produces an ASCII-only fallback filename for the legacy `filename="..."` parameter.
  public static func asciiFallbackFilename(from sanitized: String) -> String {
    let (rawStem, rawExt) = splitStemAndExtension(sanitized)
    let asciiStem = filterPrintableASCII(rawStem).trimmingCharacters(in: .whitespaces)
      .drop(while: { $0 == "." || $0 == " " })
    let asciiExt = filterPrintableASCII(rawExt).trimmingCharacters(in: .whitespaces)
      .drop(while: { $0 == "." || $0 == " " })

    let finalStem = asciiStem.isEmpty ? fallbackFilename : String(asciiStem)
    if asciiExt.isEmpty {
      return finalStem
    }
    return "\(finalStem).\(asciiExt)"
  }

  /// Builds `attachment; filename="<ascii>"; filename*=UTF-8''<rfc5987>` (omitting `filename*`
  /// when the sanitized name is already pure safe ASCII).
  public static func contentDispositionHeader(for rawFilename: String) -> String {
    let sanitized = sanitizeFilename(rawFilename)
    let ascii = asciiFallbackFilename(from: sanitized)
    if ascii == sanitized && isPureSafeASCII(sanitized) {
      return "attachment; filename=\"\(ascii)\""
    }
    let encoded = rfc5987PercentEncode(sanitized)
    return "attachment; filename=\"\(ascii)\"; filename*=UTF-8''\(encoded)"
  }

  /// Percent-encodes UTF-8 bytes outside RFC 5987 `attr-char` using uppercase hex digits.
  public static func rfc5987PercentEncode(_ string: String) -> String {
    let hex: [Character] = Array("0123456789ABCDEF")
    var output = ""
    for byte in string.utf8 {
      if isRFC5987AttrChar(byte) {
        output.append(Character(UnicodeScalar(byte)))
      } else {
        output.append("%")
        output.append(hex[Int(byte >> 4)])
        output.append(hex[Int(byte & 0x0F)])
      }
    }
    return output
  }

  private static func isForbiddenScalar(_ scalar: UnicodeScalar) -> Bool {
    let value = scalar.value
    // ASCII C0 controls, DEL, and header/path delimiters.
    if value <= 0x1F || value == 0x7F {
      return true
    }
    switch value {
    case 0x22, 0x2F, 0x3B, 0x5C:  // " / ; \
      return true
    case 0x80...0x9F:  // C1 control characters
      return true
    case 0x061C,  // Arabic letter mark
      0x200E, 0x200F,  // LRM, RLM
      0x2028, 0x2029,  // Line / paragraph separators
      0x202A...0x202E,  // Bidi embedding / override
      0x2066...0x2069:  // Bidi isolate
      return true
    default:
      return false
    }
  }

  private static func splitStemAndExtension(_ filename: String) -> (stem: String, ext: String) {
    guard let dotIndex = filename.lastIndex(of: ".") else {
      return (filename, "")
    }
    let stem = String(filename[..<dotIndex])
    let ext = String(filename[filename.index(after: dotIndex)...])
    return (stem, ext)
  }

  private static func truncatePreservingExtension(_ filename: String, maxBytes: Int) -> String {
    guard filename.utf8.count > maxBytes else { return filename }
    let (stem, ext) = splitStemAndExtension(filename)
    if !ext.isEmpty && ext.utf8.count <= maxPreservedExtensionUTF8Bytes {
      let extWithDot = ".\(ext)"
      let stemBudget = maxBytes - extWithDot.utf8.count
      if stemBudget > 0 {
        let truncatedStem = truncateScalars(stem, maxUTF8Bytes: stemBudget)
        let finalStem = truncatedStem.isEmpty ? fallbackFilename : truncatedStem
        let candidate = finalStem + extWithDot
        if candidate.utf8.count <= maxBytes {
          return candidate
        }
      }
    }
    let truncated = truncateScalars(filename, maxUTF8Bytes: maxBytes)
    return truncated.isEmpty ? fallbackFilename : truncated
  }

  private static func truncateScalars(_ string: String, maxUTF8Bytes: Int) -> String {
    var result = ""
    var byteCount = 0
    for scalar in string.unicodeScalars {
      let scalarSize = scalar.utf8.count
      if byteCount + scalarSize > maxUTF8Bytes {
        break
      }
      result.unicodeScalars.append(scalar)
      byteCount += scalarSize
    }
    return result
  }

  private static func filterPrintableASCII(_ string: String) -> String {
    var result = ""
    for scalar in string.unicodeScalars {
      let value = scalar.value
      guard value >= 0x20 && value <= 0x7E else { continue }
      // Exclude ", \, ;, /, and % from legacy quoted-string filename.
      if value == 0x22 || value == 0x5C || value == 0x3B || value == 0x2F || value == 0x25 {
        continue
      }
      result.unicodeScalars.append(scalar)
    }
    return result
  }

  private static func isPureSafeASCII(_ string: String) -> Bool {
    string.unicodeScalars.allSatisfy { scalar in
      let v = scalar.value
      return v >= 0x20 && v <= 0x7E
        && v != 0x22 && v != 0x5C && v != 0x3B && v != 0x2F && v != 0x25
    }
  }

  private static func isRFC5987AttrChar(_ byte: UInt8) -> Bool {
    if (byte >= 0x41 && byte <= 0x5A)
      || (byte >= 0x61 && byte <= 0x7A)
      || (byte >= 0x30 && byte <= 0x39)
    {
      return true
    }
    switch byte {
    case 0x21, 0x23, 0x24, 0x26, 0x2B, 0x2D, 0x2E, 0x5E, 0x5F, 0x60, 0x7C, 0x7E:
      return true
    default:
      return false
    }
  }
}

/// Builds hardened HTTP/1.1 responses for the single-file download server.
public enum LANShareHTTPResponse {
  private static let notFoundBody = Data("Not Found\n".utf8)
  private static let methodNotAllowedBody = Data("Method Not Allowed\n".utf8)
  private static let badRequestBody = Data("Bad Request\n".utf8)
  private static let headersTooLargeBody = Data("Request Header Fields Too Large\n".utf8)

  public static func fileHeaders(filename: String, byteCount: Int64) -> Data {
    let disposition = LANShareHeaderSanitizer.contentDispositionHeader(for: filename)
    let lines = [
      "HTTP/1.1 200 OK",
      "Content-Type: application/octet-stream",
      "Content-Length: \(byteCount)",
      "Content-Disposition: \(disposition)",
      "Accept-Ranges: none",
      "X-Content-Type-Options: nosniff",
      "Cache-Control: no-store",
      "Referrer-Policy: no-referrer",
      "Content-Security-Policy: default-src 'none'",
      "Connection: close",
      "",
      "",
    ]
    return Data(lines.joined(separator: "\r\n").utf8)
  }

  public static func notFound(includeBody: Bool = true) -> Data {
    errorResponse(status: "404 Not Found", body: notFoundBody, includeBody: includeBody)
  }

  public static func methodNotAllowed(includeBody: Bool = true) -> Data {
    errorResponse(
      status: "405 Method Not Allowed",
      body: methodNotAllowedBody,
      extraHeaders: ["Allow: GET, HEAD"],
      includeBody: includeBody
    )
  }

  public static func badRequest() -> Data {
    errorResponse(status: "400 Bad Request", body: badRequestBody, includeBody: true)
  }

  public static func headersTooLarge() -> Data {
    errorResponse(
      status: "431 Request Header Fields Too Large",
      body: headersTooLargeBody,
      includeBody: true
    )
  }

  private static func errorResponse(
    status: String,
    body: Data,
    extraHeaders: [String] = [],
    includeBody: Bool
  ) -> Data {
    var lines = [
      "HTTP/1.1 \(status)",
      "Content-Type: text/plain; charset=utf-8",
      "Content-Length: \(body.count)",
      "X-Content-Type-Options: nosniff",
      "Cache-Control: no-store",
      "Referrer-Policy: no-referrer",
      "Content-Security-Policy: default-src 'none'",
      "Connection: close",
    ]
    lines.append(contentsOf: extraHeaders)
    lines.append("")
    lines.append("")
    var data = Data(lines.joined(separator: "\r\n").utf8)
    if includeBody {
      data.append(body)
    }
    return data
  }
}
