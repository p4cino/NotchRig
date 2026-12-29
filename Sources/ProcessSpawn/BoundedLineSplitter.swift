import Foundation

/// Splits a byte stream into UTF-8 lines with a hard per-line size limit.
///
/// Lines longer than `limit` are dropped cleanly until the next newline byte so malformed or
/// runaway subprocess output cannot exhaust memory. Empty lines are never emitted.
public struct BoundedLineSplitter: Sendable {
  public static let defaultMaximumLineBytes = 6 * 1024 * 1024

  public let limit: Int
  private var pending = Data()
  private var isDropping = false

  public init(limit: Int = Self.defaultMaximumLineBytes) {
    self.limit = max(1, limit)
  }

  /// Appends `data` and returns all complete lines decoded so far.
  public mutating func append(_ data: Data) -> [String] {
    var lines: [String] = []
    var rest = data[...]
    while let newline = rest.firstIndex(of: UInt8(ascii: "\n")) {
      accumulate(rest[..<newline])
      if !isDropping, let line = takeLine() {
        lines.append(line)
      }
      isDropping = false
      rest = rest[rest.index(after: newline)...]
    }
    accumulate(rest)
    return lines
  }

  /// Flushes a trailing line that did not end with a newline.
  public mutating func finish() -> String? {
    guard !isDropping, !pending.isEmpty else {
      pending.removeAll(keepingCapacity: false)
      isDropping = false
      return nil
    }
    return takeLine()
  }

  private mutating func accumulate(_ slice: Data.SubSequence) {
    guard !isDropping, !slice.isEmpty else { return }
    if pending.count + slice.count > limit {
      pending.removeAll(keepingCapacity: false)
      isDropping = true
      return
    }
    pending.append(contentsOf: slice)
  }

  /// Returns nil for an empty line so a flood of blank lines never reaches the consumer.
  private mutating func takeLine() -> String? {
    if pending.last == UInt8(ascii: "\r") {
      pending.removeLast()
    }
    defer { pending.removeAll(keepingCapacity: false) }
    guard !pending.isEmpty else { return nil }
    return String(decoding: pending, as: UTF8.self)
  }
}
