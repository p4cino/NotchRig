import Foundation

/// Bounded tail ring buffer storing raw combined stdout/stderr bytes up to `capacity` bytes.
/// When overflowing, oldest bytes are dropped and UTF-8 continuation bytes at the cut boundary
/// are skipped when decoding to text.
struct TerminalOutputBuffer: Sendable, Equatable {
  static let defaultCapacity = 256 * 1024

  let capacity: Int
  private(set) var bytes: Data
  private(set) var wasTruncated = false

  init(capacity: Int = Self.defaultCapacity) {
    self.capacity = max(1, capacity)
    self.bytes = Data()
    self.bytes.reserveCapacity(min(self.capacity, 8192))
  }

  mutating func append(_ chunk: Data) {
    guard !chunk.isEmpty else { return }
    if chunk.count >= capacity {
      wasTruncated = true
      let start = chunk.index(chunk.endIndex, offsetBy: -capacity)
      bytes = Data(chunk[start...])
      return
    }

    let overflow = (bytes.count + chunk.count) - capacity
    if overflow > 0 {
      wasTruncated = true
      let keepStart = bytes.index(bytes.startIndex, offsetBy: overflow)
      var next = Data(bytes[keepStart...])
      next.append(chunk)
      bytes = next
    } else {
      bytes.append(chunk)
    }
  }

  /// Decodes the retained bytes as UTF-8, advancing past any orphaned continuation bytes at the
  /// start if the buffer was truncated mid-codepoint.
  func decodedString() -> String {
    guard !bytes.isEmpty else { return "" }
    guard wasTruncated else {
      return String(decoding: bytes, as: UTF8.self)
    }
    var start = bytes.startIndex
    var skipped = 0
    // A valid UTF-8 scalar has at most 3 continuation bytes following its lead byte.
    while start < bytes.endIndex, skipped < 3, (bytes[start] & 0xC0) == 0x80 {
      start = bytes.index(after: start)
      skipped += 1
    }
    return String(decoding: bytes[start...], as: UTF8.self)
  }

  /// Returns sanitized text suitable for display and copying.
  func sanitizedString() -> String {
    TerminalOutputSanitizer.sanitize(decodedString())
  }
}

/// Linear-time sanitizer that removes ANSI escape sequences (CSI, OSC, DCS, APC, PM), unsafe
/// C0/C1 controls, and Unicode bidirectional override characters while keeping `\n` and `\t`.
enum TerminalOutputSanitizer {
  private static let maxEscapeSequenceScalars = 1_024

  private enum State {
    case ground
    case escape
    case csi
    case stringSequence  // OSC / DCS / APC / PM terminated by BEL or ST (ESC \)
    case stringEscape
  }

  static func sanitize(_ raw: String) -> String {
    var output = String.UnicodeScalarView()
    output.reserveCapacity(raw.unicodeScalars.count)

    var state: State = .ground
    var seqLength = 0
    var previousWasCR = false

    for scalar in raw.unicodeScalars {
      let value = scalar.value

      switch state {
      case .ground:
        if value == 0x1B {
          previousWasCR = false
          state = .escape
          seqLength = 0
          continue
        }
        if value == 0x0D {  // '\r'
          previousWasCR = true
          continue
        }
        if value == 0x0A {  // '\n'
          previousWasCR = false
          output.append(scalar)
          continue
        }
        if previousWasCR {
          // Bare '\r' followed by text starts a new visual line instead of overwriting content.
          output.append(UnicodeScalar(0x0A))
          previousWasCR = false
        }
        if value == 0x09 {  // '\t'
          output.append(scalar)
          continue
        }
        if isUnsafeControl(value) {
          continue
        }
        output.append(scalar)

      case .escape:
        seqLength += 1
        if value == 0x5B {  // '[' -> CSI
          state = .csi
          seqLength = 0
        } else if value == 0x5D || value == 0x50 || value == 0x5F || value == 0x5E {
          // ']' OSC, 'P' DCS, '_' APC, '^' PM
          state = .stringSequence
          seqLength = 0
        } else if value >= 0x40 && value <= 0x7E {
          // Two-byte escape sequence (e.g. ESC c, ESC M)
          state = .ground
        } else if seqLength > maxEscapeSequenceScalars {
          state = .ground
        }

      case .csi:
        seqLength += 1
        if (value >= 0x40 && value <= 0x7E) || seqLength > maxEscapeSequenceScalars {
          state = .ground
        }

      case .stringSequence:
        seqLength += 1
        if value == 0x07 || seqLength > maxEscapeSequenceScalars {  // BEL or runaway bound
          state = .ground
        } else if value == 0x1B {
          state = .stringEscape
        }

      case .stringEscape:
        if value == 0x5C {  // '\' -> ST
          state = .ground
        } else {
          state = .stringSequence
          seqLength += 1
          if seqLength > maxEscapeSequenceScalars {
            state = .ground
          }
        }
      }
    }

    return String(output)
  }

  /// Truncates text to at most `maxBytes` UTF-8 bytes without splitting a scalar.
  static func truncateUTF8(_ text: String, maxBytes: Int) -> String {
    guard maxBytes > 0 else { return "" }
    guard text.utf8.count > maxBytes else { return text }
    var byteCount = 0
    var result = ""
    for scalar in text.unicodeScalars {
      let scalarBytes = scalar.utf8.count
      if byteCount + scalarBytes > maxBytes { break }
      result.unicodeScalars.append(scalar)
      byteCount += scalarBytes
    }
    return result
  }

  /// Removes control and bidi characters for single-line labels (Live Activity, command palette).
  static func singleLinePreview(_ text: String, maxLength: Int = 48) -> String {
    let cleaned = sanitize(text)
      .replacingOccurrences(of: "\n", with: " ")
      .replacingOccurrences(of: "\t", with: " ")
      .trimmingCharacters(in: .whitespaces)
    if cleaned.count <= maxLength { return cleaned }
    return String(cleaned.prefix(max(0, maxLength - 1))) + "…"
  }

  private static func isUnsafeControl(_ value: UInt32) -> Bool {
    // C0 controls (except \t, \n handled above), DEL, C1 controls (0x80..0x9F).
    if value < 0x20 || (value >= 0x7F && value <= 0x9F) {
      return true
    }
    // Unicode bidi directional controls (Trojan Source / spoofing protection).
    switch value {
    case 0x061C, 0x200E, 0x200F, 0x202A...0x202E, 0x2066...0x2069:
      return true
    default:
      return false
    }
  }
}
