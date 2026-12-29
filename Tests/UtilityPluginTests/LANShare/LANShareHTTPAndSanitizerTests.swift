import Foundation
import Testing

@testable import PluginLANShare

@Suite("LANShareHTTPParser and Sanitizer")
struct LANShareHTTPAndSanitizerTests {
  private let validToken = String(repeating: "A", count: 43)

  @Test("Parses valid GET and HEAD HTTP/1.1 requests")
  func validRequests() {
    let raw =
      "GET /download/\(validToken) HTTP/1.1\r\nHost: 192.168.1.5:50000\r\nUser-Agent: Test\r\n\r\n"
    let parsed = LANShareHTTPParser.parse(Data(raw.utf8))
    #expect(
      parsed
        == .request(
          LANShareHTTPRequest(
            method: "GET",
            target: "/download/\(validToken)",
            version: "HTTP/1.1",
            headers: ["host": "192.168.1.5:50000", "user-agent": "Test"]
          )
        )
    )

    let head =
      "HEAD /download/\(validToken) HTTP/1.1\r\nHost: 192.168.1.5:50000\r\nContent-Length: 0\r\n\r\n"
    let parsedHead = LANShareHTTPParser.parse(Data(head.utf8))
    guard case .request(let request) = parsedHead else {
      Issue.record("Expected parsed HEAD request, got \(parsedHead)")
      return
    }
    #expect(request.method == "HEAD")
    #expect(request.headers["content-length"] == "0")
  }

  @Test("Handles incremental chunks and exact 8 KiB header boundary")
  func incrementalAndBoundary() {
    let part1 = Data("GET /download/\(validToken) HTTP/1.1\r\nHo".utf8)
    let part2 = Data("st: 192.168.1.5:1234\r\n\r\n".utf8)
    #expect(LANShareHTTPParser.parse(part1) == .incomplete)
    guard case .request = LANShareHTTPParser.parse(part1 + part2) else {
      Issue.record("Expected combined chunks to parse cleanly")
      return
    }

    // Exact 8192 bytes INCLUDING \r\n\r\n -> succeeds.
    let prefix = "GET /download/\(validToken) HTTP/1.1\r\nHost: 192.168.1.5:1234\r\nX-Pad: "
    let suffix = "\r\n\r\n"
    let padLength = LANShareHTTPConstants.maxHeaderBytes - prefix.utf8.count - suffix.utf8.count
    let exact8KiB = Data((prefix + String(repeating: "z", count: padLength) + suffix).utf8)
    #expect(exact8KiB.count == LANShareHTTPConstants.maxHeaderBytes)
    guard case .request = LANShareHTTPParser.parse(exact8KiB) else {
      Issue.record("Expected exact 8192-byte header block to succeed")
      return
    }

    // 8192 bytes WITHOUT terminator -> headersTooLarge (431).
    let noTerminator8KiB = Data(
      String(repeating: "z", count: LANShareHTTPConstants.maxHeaderBytes).utf8)
    #expect(LANShareHTTPParser.parse(noTerminator8KiB) == .headersTooLarge)

    // 8193 bytes WITH terminator -> headersTooLarge (431).
    let over8KiB = Data((prefix + String(repeating: "z", count: padLength + 1) + suffix).utf8)
    #expect(over8KiB.count == LANShareHTTPConstants.maxHeaderBytes + 1)
    #expect(LANShareHTTPParser.parse(over8KiB) == .headersTooLarge)
  }

  @Test(
    "Rejects malformed line endings, NUL, HTTP/1.0, smuggling, duplicate Host, Expect, trailing bytes"
  )
  func rejectsMalformedAndSmuggling() {
    let cases: [String] = [
      // Bare LF
      "GET /download/\(validToken) HTTP/1.1\nHost: 192.168.1.5:1\r\n\r\n",
      // Lone CR
      "GET /download/\(validToken) HTTP/1.1\rHost: 192.168.1.5:1\r\n\r\n",
      // NUL byte
      "GET /download/\(validToken) HTTP/1.1\r\nHost: 192.168.1.5:1\0\r\n\r\n",
      // HTTP/1.0 rejected
      "GET /download/\(validToken) HTTP/1.0\r\nHost: 192.168.1.5:1\r\n\r\n",
      // Missing Host
      "GET /download/\(validToken) HTTP/1.1\r\n\r\n",
      // Case-insensitive duplicate Host
      "GET /download/\(validToken) HTTP/1.1\r\nHost: 192.168.1.5:1\r\nhost: evil.local\r\n\r\n",
      // Transfer-Encoding smuggling attempt
      "GET /download/\(validToken) HTTP/1.1\r\nHost: 192.168.1.5:1\r\nTransfer-Encoding: chunked\r\n\r\n",
      // Non-zero or non-canonical Content-Length
      "GET /download/\(validToken) HTTP/1.1\r\nHost: 192.168.1.5:1\r\nContent-Length: 5\r\n\r\n",
      "GET /download/\(validToken) HTTP/1.1\r\nHost: 192.168.1.5:1\r\nContent-Length: 00\r\n\r\n",
      "GET /download/\(validToken) HTTP/1.1\r\nHost: 192.168.1.5:1\r\nContent-Length: +0\r\n\r\n",
      // Duplicate Content-Length
      "GET /download/\(validToken) HTTP/1.1\r\nHost: 192.168.1.5:1\r\nContent-Length: 0\r\nContent-Length: 0\r\n\r\n",
      // Expect header rejected
      "GET /download/\(validToken) HTTP/1.1\r\nHost: 192.168.1.5:1\r\nExpect: 100-continue\r\n\r\n",
      // Trailing bytes / pipelining
      "GET /download/\(validToken) HTTP/1.1\r\nHost: 192.168.1.5:1\r\n\r\nGET / HTTP/1.1\r\n\r\n",
      // Tab / double-space in request line
      "GET\t/download/\(validToken) HTTP/1.1\r\nHost: 192.168.1.5:1\r\n\r\n",
      "GET  /download/\(validToken) HTTP/1.1\r\nHost: 192.168.1.5:1\r\n\r\n",
      // Obs-fold
      "GET /download/\(validToken) HTTP/1.1\r\nHost: 192.168.1.5:1\r\n folded\r\n\r\n",
      // Whitespace before colon
      "GET /download/\(validToken) HTTP/1.1\r\nHost : 192.168.1.5:1\r\n\r\n",
      // Lowercase method
      "get /download/\(validToken) HTTP/1.1\r\nHost: 192.168.1.5:1\r\n\r\n",
    ]

    for raw in cases {
      let result = LANShareHTTPParser.parse(Data(raw.utf8))
      guard case .badRequest = result else {
        Issue.record("Expected .badRequest for \(raw.debugDescription), got \(result)")
        return
      }
    }
  }

  @Test("Sanitizes filenames against CRLF, quotes, slashes, controls, bidi, and dot-only names")
  func sanitizesFilenames() {
    let injected = "evil\r\nSet-Cookie: a=1; \"quoted\"\\path/\u{202E}txt.pdf"
    let sanitized = LANShareHeaderSanitizer.sanitizeFilename(injected)
    #expect(!sanitized.contains("\r"))
    #expect(!sanitized.contains("\n"))
    #expect(!sanitized.contains("\""))
    #expect(!sanitized.contains("\\"))
    #expect(!sanitized.contains("/"))
    #expect(!sanitized.contains(";"))
    #expect(!sanitized.contains("\u{202E}"))

    #expect(LANShareHeaderSanitizer.sanitizeFilename("...") == "download")
    #expect(LANShareHeaderSanitizer.sanitizeFilename("\r\n\0") == "download")
    #expect(LANShareHeaderSanitizer.sanitizeFilename(".hidden.txt") == "hidden.txt")

    // Pure non-ASCII stem preserves extension in ASCII fallback.
    let japanese = LANShareHeaderSanitizer.contentDispositionHeader(for: "日本語.pdf")
    #expect(japanese.contains("filename=\"download.pdf\""))
    #expect(japanese.contains("filename*=UTF-8''%E6%97%A5%E6%9C%AC%E8%AA%9E.pdf"))

    // RFC 5987 encodes spaces as %20 (never +), single quotes, and %.
    let encoded = LANShareHeaderSanitizer.rfc5987PercentEncode("a b'c%d")
    #expect(encoded == "a%20b%27c%25d")

    // Long multi-byte filename truncates without splitting scalars and keeps extension.
    let longName = String(repeating: "ż", count: 140) + ".tar.gz"
    let truncated = LANShareHeaderSanitizer.sanitizeFilename(longName)
    #expect(truncated.utf8.count <= LANShareHeaderSanitizer.maxFilenameUTF8Bytes)
    #expect(truncated.hasSuffix(".gz"))
  }

  @Test("Response builders emit required security headers and uniform error content types")
  func responseHeaders() {
    let ok = String(
      decoding: LANShareHTTPResponse.fileHeaders(filename: "report.pdf", byteCount: 42),
      as: UTF8.self
    )
    #expect(ok.contains("HTTP/1.1 200 OK\r\n"))
    #expect(ok.contains("Content-Type: application/octet-stream\r\n"))
    #expect(ok.contains("Content-Length: 42\r\n"))
    #expect(ok.contains("Content-Disposition: attachment; filename=\"report.pdf\"\r\n"))
    #expect(ok.contains("X-Content-Type-Options: nosniff\r\n"))
    #expect(ok.contains("Cache-Control: no-store\r\n"))
    #expect(ok.contains("Connection: close\r\n"))

    let notFound = String(decoding: LANShareHTTPResponse.notFound(), as: UTF8.self)
    #expect(notFound.contains("HTTP/1.1 404 Not Found\r\n"))
    #expect(notFound.contains("Content-Type: text/plain; charset=utf-8\r\n"))
    #expect(notFound.contains("X-Content-Type-Options: nosniff\r\n"))

    let methodNotAllowed = String(decoding: LANShareHTTPResponse.methodNotAllowed(), as: UTF8.self)
    #expect(methodNotAllowed.contains("HTTP/1.1 405 Method Not Allowed\r\n"))
    #expect(methodNotAllowed.contains("Allow: GET, HEAD\r\n"))
    #expect(methodNotAllowed.contains("Content-Type: text/plain; charset=utf-8\r\n"))
  }
}
