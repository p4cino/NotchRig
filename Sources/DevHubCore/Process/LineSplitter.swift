import Foundation

/// Cuts a byte stream into lines without splitting multi-byte characters.
struct LineSplitter {
  /// A single event of an agent can embed a whole file, but not without bound.
  static let maximumLineBytes = 16 * 1024 * 1024

  private let limit: Int
  private var pending = Data()
  private var isSkipping = false

  init(limit: Int = Self.maximumLineBytes) {
    self.limit = limit
  }

  /// Returns the lines completed by `data`. A line longer than the limit is dropped.
  mutating func append(_ data: Data) -> [String] {
    var lines: [String] = []
    var rest = data[...]
    while let newline = rest.firstIndex(of: UInt8(ascii: "\n")) {
      accumulate(rest[..<newline])
      if !isSkipping {
        lines.append(takeLine())
      }
      isSkipping = false
      rest = rest[rest.index(after: newline)...]
    }
    accumulate(rest)
    return lines
  }

  /// Returns the last line if the stream did not end with a newline.
  mutating func finish() -> String? {
    pending.isEmpty ? nil : takeLine()
  }

  private mutating func accumulate(_ bytes: Data) {
    guard !isSkipping else { return }
    if pending.count + bytes.count > limit {
      pending = Data()
      isSkipping = true
    } else {
      pending.append(bytes)
    }
  }

  private mutating func takeLine() -> String {
    if pending.last == UInt8(ascii: "\r") {
      pending.removeLast()
    }
    defer { pending = Data() }
    return String(decoding: pending, as: UTF8.self)
  }
}
