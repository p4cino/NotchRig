import Foundation
import Testing

@testable import PluginNotchTerminal

@Suite("NotchTerminalOutput")
struct NotchTerminalOutputTests {
  @Test("Tail ring buffer caps at 256 KiB and skips orphaned UTF-8 continuation bytes")
  func tailRingAndUTF8Boundary() {
    var buffer = TerminalOutputBuffer(capacity: 5)
    // "😀" is 4 UTF-8 bytes (F0 9F 98 80). Last 5 bytes of "12😀34" are [9F 98 80 33 34],
    // so decoding must skip the 3 orphaned continuation bytes and yield "34".
    buffer.append(Data("12😀34".utf8))
    #expect(buffer.wasTruncated)
    #expect(buffer.bytes.count == 5)
    #expect(buffer.decodedString() == "34")

    var big = TerminalOutputBuffer()
    let chunk = Data(
      repeating: UInt8(ascii: "A"), count: TerminalOutputBuffer.defaultCapacity + 123)
    big.append(chunk)
    #expect(big.wasTruncated)
    #expect(big.bytes.count == TerminalOutputBuffer.defaultCapacity)
  }

  @Test("Sanitizer strips split ANSI CSI/OSC/DCS sequences, C1, and bidi overrides")
  func sanitizerHandlesEscapesAndBidi() {
    var buffer = TerminalOutputBuffer(capacity: 1024)
    // Split CSI escape sequence across two separate appends.
    buffer.append(Data("\u{1B}[3".utf8))
    buffer.append(Data("1mred\u{1B}[0m".utf8))
    #expect(buffer.sanitizedString() == "red")

    let dirty =
      "ok\u{1B}]0;title\u{07}!\u{1B}Pignored\u{1B}\\?\u{202E}bidi\u{2066}\r\nline2\rline3\tend\u{00}"
    let cleaned = TerminalOutputSanitizer.sanitize(dirty)
    #expect(cleaned == "ok!?bidi\nline2\nline3\tend")
  }
}
