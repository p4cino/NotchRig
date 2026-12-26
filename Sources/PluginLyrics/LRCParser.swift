import Foundation

/// Pure-Swift, linear-time parser for synchronized (`.lrc`) and plain-text lyrics.
enum LRCParser {
  static let maximumLines = 5_000
  static let maximumLineCharacters = 1_000
  static let maximumOffsetMilliseconds: Double = 600_000

  /// Parses an LRC document into time-ordered `SyncedLyrics`.
  ///
  /// Applies the standard LRC `[offset:]` convention: a positive offset (such as
  /// `[offset:+500]`) shifts lyrics **earlier** by that duration
  /// (`adjusted = max(0, rawTimestamp - offset / 1000)`), while a negative offset shifts them
  /// later.
  ///
  /// Empty timestamped lines are preserved as instrumental-break markers (`text == ""`), but
  /// returns `nil` when the document contains zero non-empty lyric lines.
  static func parse(_ raw: String) -> SyncedLyrics? {
    let content = stripBOM(raw)
    var metadata = LRCMetadata()
    var rawEntries: [(timestamp: TimeInterval, order: Int, text: String)] = []

    for line in content.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
      if rawEntries.count >= maximumLines {
        break
      }
      let bytes = Array(line.utf8)
      let parsed = parseLeadingTimestamps(in: bytes)
      if parsed.timestamps.isEmpty {
        parseMetadataTag(in: bytes, into: &metadata)
        continue
      }

      let body = String(decoding: bytes[parsed.bodyStart...], as: UTF8.self)
      let withoutInlineTags = stripInlineTags(body)
      let sanitized = withoutInlineTags.sanitizedLyricText
      let text = sanitized.truncatedLyric(to: maximumLineCharacters)

      for timestamp in parsed.timestamps {
        if rawEntries.count >= maximumLines {
          break
        }
        rawEntries.append((timestamp: timestamp, order: rawEntries.count, text: text))
      }
    }

    guard !rawEntries.isEmpty, rawEntries.contains(where: { !$0.text.isEmpty }) else {
      return nil
    }

    let offsetSeconds = metadata.offsetMilliseconds / 1000.0
    let sorted =
      rawEntries
      .map { entry in
        (
          timestamp: max(0, entry.timestamp - offsetSeconds),
          order: entry.order,
          text: entry.text
        )
      }
      .sorted { lhs, rhs in
        if lhs.timestamp != rhs.timestamp {
          return lhs.timestamp < rhs.timestamp
        }
        return lhs.order < rhs.order
      }

    let lines = sorted.enumerated().map { index, entry in
      LyricLine(id: index, timestamp: entry.timestamp, text: entry.text)
    }
    return SyncedLyrics(metadata: metadata, lines: lines)
  }

  /// Parses plain, unsynchronized lyrics into sanitized, non-empty lines capped at `maximumLines`.
  static func parsePlain(_ raw: String) -> [String] {
    let content = stripBOM(raw)
    var result: [String] = []
    for line in content.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
      let sanitized = String(line).sanitizedLyricText.truncatedLyric(to: maximumLineCharacters)
      guard !sanitized.isEmpty else { continue }
      result.append(sanitized)
      if result.count >= maximumLines {
        break
      }
    }
    return result
  }

  // MARK: - Line Scanners

  private static func stripBOM(_ raw: String) -> Substring {
    if let first = raw.unicodeScalars.first, first == "\u{FEFF}" {
      let afterBOM = raw.unicodeScalars.index(after: raw.unicodeScalars.startIndex)
      return raw[afterBOM...]
    }
    return raw[...]
  }

  private static func parseLeadingTimestamps(
    in bytes: [UInt8]
  ) -> (timestamps: [TimeInterval], bodyStart: Int) {
    var index = skipHorizontalSpaces(in: bytes, from: 0)
    var timestamps: [TimeInterval] = []

    while index < bytes.count {
      let candidateStart = timestamps.isEmpty ? index : skipHorizontalSpaces(in: bytes, from: index)
      guard let parsed = parseTimestamp(in: bytes, from: candidateStart) else {
        break
      }
      timestamps.append(parsed.timestamp)
      index = parsed.nextIndex
    }

    return (timestamps, timestamps.isEmpty ? 0 : index)
  }

  private static func parseTimestamp(
    in bytes: [UInt8],
    from start: Int
  ) -> (timestamp: TimeInterval, nextIndex: Int)? {
    guard start < bytes.count, bytes[start] == 0x5B else { return nil }  // '['
    var i = start + 1

    // Minutes: 1..4 ASCII digits.
    var minutes = 0
    var minuteDigits = 0
    while i < bytes.count, isASCIIDigit(bytes[i]) {
      minuteDigits += 1
      if minuteDigits > 4 { return nil }
      minutes = minutes * 10 + Int(bytes[i] - 0x30)
      i += 1
    }
    guard minuteDigits >= 1 else { return nil }

    // ':' separator.
    guard i < bytes.count, bytes[i] == 0x3A else { return nil }
    i += 1

    // Seconds: exactly 2 ASCII digits in 00..59.
    guard i + 1 < bytes.count, isASCIIDigit(bytes[i]), isASCIIDigit(bytes[i + 1]) else {
      return nil
    }
    let seconds = Int(bytes[i] - 0x30) * 10 + Int(bytes[i + 1] - 0x30)
    guard seconds < 60 else { return nil }
    i += 2

    // Optional fraction: '.' or ':' followed by 1..6 ASCII digits.
    var fraction: TimeInterval = 0
    if i < bytes.count, bytes[i] == 0x2E || bytes[i] == 0x3A {
      i += 1
      var fracValue = 0
      var divisor = 1
      var fracDigits = 0
      while i < bytes.count, isASCIIDigit(bytes[i]) {
        fracDigits += 1
        if fracDigits > 6 { return nil }
        fracValue = fracValue * 10 + Int(bytes[i] - 0x30)
        divisor *= 10
        i += 1
      }
      guard fracDigits >= 1 else { return nil }
      fraction = Double(fracValue) / Double(divisor)
    }

    guard i < bytes.count, bytes[i] == 0x5D else { return nil }  // ']'
    let timestamp = Double(minutes * 60 + seconds) + fraction
    return (timestamp, i + 1)
  }

  private static func parseMetadataTag(in bytes: [UInt8], into metadata: inout LRCMetadata) {
    let start = skipHorizontalSpaces(in: bytes, from: 0)
    let end = trimTrailingHorizontalSpaces(in: bytes, downTo: start)
    guard end - start >= 4, bytes[start] == 0x5B, bytes[end - 1] == 0x5D else { return }

    let innerStart = start + 1
    let innerEnd = end - 1
    guard let colonIndex = bytes[innerStart..<innerEnd].firstIndex(of: 0x3A) else { return }

    let keyStart = skipHorizontalSpaces(in: bytes, from: innerStart)
    let keyEnd = trimTrailingHorizontalSpaces(in: bytes, downTo: keyStart, initialEnd: colonIndex)
    guard keyEnd > keyStart else { return }

    let key = String(decoding: bytes[keyStart..<keyEnd], as: UTF8.self).lowercased()
    let rawValue = String(decoding: bytes[(colonIndex + 1)..<innerEnd], as: UTF8.self)
    let value = rawValue.sanitizedLyricText

    switch key {
    case "ti":
      if !value.isEmpty { metadata.title = value }
    case "ar":
      if !value.isEmpty { metadata.artist = value }
    case "al":
      if !value.isEmpty { metadata.album = value }
    case "au":
      if !value.isEmpty { metadata.author = value }
    case "by":
      if !value.isEmpty { metadata.by = value }
    case "offset":
      if let parsed = Double(value), parsed.isFinite {
        metadata.offsetMilliseconds = min(
          max(parsed, -maximumOffsetMilliseconds),
          maximumOffsetMilliseconds
        )
      }
    default:
      break
    }
  }

  private static func stripInlineTags(_ text: String) -> String {
    guard text.utf8.contains(0x3C) else { return text }  // '<'
    let bytes = Array(text.utf8)
    var output: [UInt8] = []
    output.reserveCapacity(bytes.count)
    var index = 0
    while index < bytes.count {
      if bytes[index] == 0x3C, let tagEnd = inlineTagEndIndex(in: bytes, from: index) {
        index = tagEnd
        continue
      }
      output.append(bytes[index])
      index += 1
    }
    return String(decoding: output, as: UTF8.self)
  }

  private static func inlineTagEndIndex(in bytes: [UInt8], from start: Int) -> Int? {
    var i = start + 1
    let minStart = i
    while i < bytes.count, isASCIIDigit(bytes[i]) {
      i += 1
    }
    guard i > minStart, i < bytes.count, bytes[i] == 0x3A else { return nil }
    i += 1

    guard i + 1 < bytes.count, isASCIIDigit(bytes[i]), isASCIIDigit(bytes[i + 1]) else {
      return nil
    }
    i += 2

    if i < bytes.count, bytes[i] == 0x2E {
      i += 1
      let fracStart = i
      while i < bytes.count, isASCIIDigit(bytes[i]) {
        i += 1
      }
      guard i > fracStart else { return nil }
    }

    guard i < bytes.count, bytes[i] == 0x3E else { return nil }  // '>'
    return i + 1
  }

  private static func skipHorizontalSpaces(in bytes: [UInt8], from start: Int) -> Int {
    var index = start
    while index < bytes.count, isHorizontalSpace(bytes[index]) {
      index += 1
    }
    return index
  }

  private static func trimTrailingHorizontalSpaces(
    in bytes: [UInt8],
    downTo start: Int,
    initialEnd: Int? = nil
  ) -> Int {
    var end = initialEnd ?? bytes.count
    while end > start, isHorizontalSpace(bytes[end - 1]) {
      end -= 1
    }
    return end
  }

  private static func isHorizontalSpace(_ byte: UInt8) -> Bool {
    byte == 0x20 || byte == 0x09
  }

  private static func isASCIIDigit(_ byte: UInt8) -> Bool {
    byte >= 0x30 && byte <= 0x39
  }
}
