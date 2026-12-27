import Foundation

/// Parses raw stdout from `whisper-cli` into clean user transcript text.
enum WhisperOutputParser {
  static let maximumOutputBytes = 256 * 1024
  static let maximumErrorBytes = 64 * 1024

  private static let ignoredMarkers: Set<String> = [
    "[blank_audio]",
    "(blank audio)",
    "[silence]",
    "(silence)",
    "[music]",
    "(music)",
    "[applause]",
    "[laughter]",
  ]

  static func parse(data: Data) throws -> String {
    guard data.count <= maximumOutputBytes else {
      throw VoiceCaptureError.whisperOutputTooLarge
    }
    let raw = String(decoding: data, as: UTF8.self)
    let lines = raw.components(separatedBy: .newlines)
    var kept: [String] = []
    for line in lines {
      let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty else { continue }
      if ignoredMarkers.contains(trimmed.lowercased()) { continue }
      // Strip bracketed leading timestamps like "[00:00:00.000 --> 00:00:02.000]  hello"
      let stripped = stripLeadingTimestamp(trimmed)
      if !stripped.isEmpty && !ignoredMarkers.contains(stripped.lowercased()) {
        kept.append(stripped)
      }
    }
    let combined = VoiceTextSanitizer.cleanField(
      kept.joined(separator: " "),
      maxLength: VoiceIntent.maxNotesLength
    )
    guard !combined.isEmpty else {
      throw VoiceCaptureError.emptyTranscript
    }
    return combined
  }

  private static func stripLeadingTimestamp(_ line: String) -> String {
    guard line.hasPrefix("["), let closing = line.firstIndex(of: "]") else {
      return line
    }
    let bracketed = line[line.index(after: line.startIndex)..<closing]
    guard bracketed.contains("-->") else { return line }
    let after = line[line.index(after: closing)...]
    return after.trimmingCharacters(in: .whitespacesAndNewlines)
  }
}
