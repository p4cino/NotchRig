import Foundation

/// What the Antigravity reader needs from the disk. The real one opens SQLite; tests use rows.
protocol AntigravityConversationStore: Sendable {
  /// The conversation databases, without opening any of them.
  func conversations(limits: UsageScanLimits) throws -> [UsageSourceFile]

  /// Hands the `data` column of `gen_metadata` of the conversation `key`, row by row in index
  /// order, to `body`, until `body` returns `false`. At most `maximumRows` rows, none larger than
  /// `maximumBytes`. It reads nothing else, and keeps no row after `body` returns.
  func enumerateGenerationBlobs(
    of key: String, maximumRows: Int, maximumBytes: Int, _ body: ([UInt8]) -> Bool
  ) throws
}

/// Reads the token counters Antigravity keeps for each model response.
///
/// Antigravity stores one `gen_metadata` row per response, a protobuf message. What was found by
/// decoding real rows with a generic wire dump (only structure and numbers were looked at), with
/// field numbers relative to the row:
///
///     1            generation
///       1.4          usage
///         1.4.1        model number
///         1.4.2        input tokens that were not served from the cache
///         1.4.3        output tokens, thinking included (always 1.4.9 + 1.4.10)
///         1.4.5        input tokens served from the cache (absent when 0)
///         1.4.7        response id, a base64url text that starts with the creation time
///         1.4.9, .10   the two parts of the output: the split is not certain, see below
///       1.20         repeated key/value text; key `model_enum` has the model's name
///
/// - Input is `1.4.2` plus `1.4.5`. The cached tokens are not part of `1.4.2`: in a conversation the
///   next response's `1.4.5` is about this one's `1.4.2 + 1.4.5`, and it is often far larger than
///   its own `1.4.2`, which a total that included the cache could not be.
/// - Time is the first four bytes of the response id, little endian, in seconds. It agrees to
///   within three seconds with the creation time of the step that holds the same response id.
/// - The row carries no price and no display name of the model, only `MODEL_PLACEHOLDER_M<n>`. The
///   name is kept as `antigravity-m<n>`, which the user can alias to a priced model.
/// - Reasoning tokens are **not reported**. `1.4.9` behaves like the thinking part and `1.4.10`
///   like the visible part, but that rests on how their size follows the text of the step, which
///   is a weak proof. Both are output and cost the same, so only the sum `1.4.3` is used.
enum AntigravityUsageParser {
  /// Counts above this are corruption, not usage: no response has a hundred million tokens, and
  /// a row that claims it would add thousands of dollars to a day.
  static let maximumTokens: UInt64 = 100_000_000
  /// 2023-11-14 and 2096-01-01 bound a response id's time to something that can be real.
  static let earliestTimestamp: UInt64 = 1_700_000_000
  static let latestTimestamp: UInt64 = 4_000_000_000

  /// One record, or `nil` when the row is not a usable response.
  static func record(from blob: [UInt8], conversation: String) -> UsageRecord? {
    guard let row = try? ProtobufMessage(blob), let generation = row.message(1),
      let usage = generation.message(4)
    else { return nil }
    guard let responseID = usage.string(7, maximumBytes: 64),
      let timestamp = timestamp(fromResponseID: responseID)
    else { return nil }
    // A row with neither an input nor an output counter is not a response.
    guard usage.varint(2) != nil || usage.varint(3) != nil else { return nil }
    guard let uncached = count(usage.varint(2)), let output = count(usage.varint(3)),
      let cached = count(usage.varint(5))
    else { return nil }
    let model = modelName(generation: generation, usage: usage)
    return UsageRecord(
      id: UsageHash.hex("antigravity:" + responseID), source: .antigravity, model: model,
      timestamp: timestamp, session: UsageHash.hex("antigravity-session:" + conversation),
      uncachedInput: uncached, cachedInput: cached, output: output)
  }

  /// A missing counter is zero; a counter that is absurdly large makes the row unusable.
  private static func count(_ value: UInt64?) -> Int? {
    guard let value else { return 0 }
    return value <= maximumTokens ? Int(value) : nil
  }

  /// `antigravity-m556` for `MODEL_PLACEHOLDER_M556`.
  private static func modelName(generation: ProtobufMessage, usage: ProtobufMessage) -> String {
    for pair in generation.messages(20) where pair.string(1, maximumBytes: 32) == "model_enum" {
      if let value = pair.string(2, maximumBytes: 64), let name = name(fromEnum: value) {
        return name
      }
    }
    // The model number is the enum number plus 1000 in every row seen. Without the enum text
    // it is kept as the number, so nothing is invented.
    if let number = usage.varint(1) ?? generation.varint(3), number <= 1_000_000 {
      return "antigravity-n\(number)"
    }
    return "antigravity-unknown"
  }

  private static func name(fromEnum value: String) -> String? {
    let prefix = "MODEL_PLACEHOLDER_"
    guard value.hasPrefix(prefix) else { return nil }
    let rest = value.dropFirst(prefix.count).lowercased()
    guard (1...12).contains(rest.utf8.count),
      rest.utf8.allSatisfy({ (0x30...0x39).contains($0) || (0x61...0x7A).contains($0) })
    else { return nil }
    return "antigravity-" + rest
  }

  /// The creation time inside a response id: base64url of `[seconds: UInt32 LE][...]`.
  static func timestamp(fromResponseID id: String) -> Int? {
    var bits: UInt64 = 0
    var count = 0
    for byte in id.utf8.prefix(6) {
      guard let value = sextet(byte) else { return nil }
      bits = bits << 6 | UInt64(value)
      count += 1
    }
    // Six characters are 36 bits: the first 32 are the four bytes.
    guard count == 6 else { return nil }
    let word = bits >> 4
    let first = (word >> 24) & 0xFF
    let second = (word >> 16) & 0xFF
    let third = (word >> 8) & 0xFF
    let fourth = word & 0xFF
    let seconds = first | (second << 8) | (third << 16) | (fourth << 24)
    guard (earliestTimestamp...latestTimestamp).contains(seconds) else { return nil }
    return Int(seconds)
  }

  private static func sextet(_ byte: UInt8) -> UInt8? {
    switch byte {
    case 0x41...0x5A: byte - 0x41
    case 0x61...0x7A: byte - 0x61 + 26
    case 0x30...0x39: byte - 0x30 + 52
    case 0x2D, 0x2B: 62
    case 0x5F, 0x2F: 63
    default: nil
    }
  }
}

/// Antigravity's local conversations as a usage source.
struct AntigravityUsageSource: UsageSource {
  let id = UsageSourceID.antigravity
  let store: any AntigravityConversationStore

  func discover(limits: UsageScanLimits) throws -> [UsageSourceFile] {
    try store.conversations(limits: limits)
  }

  func read(_ file: UsageSourceFile, limits: UsageScanLimits) throws -> UsageParseResult {
    guard file.fingerprint.size <= limits.maximumFileBytes else {
      return UsageParseResult(skippedRecords: 1)
    }
    var result = UsageParseResult()
    try store.enumerateGenerationBlobs(
      of: file.key, maximumRows: limits.maximumRecordsPerFile + 1,
      maximumBytes: limits.maximumBytesPerRecord
    ) { blob in
      if result.records.count + result.skippedRecords >= limits.maximumRecordsPerFile {
        result.isTruncated = true
        return false
      }
      if let record = AntigravityUsageParser.record(from: blob, conversation: file.key) {
        result.records.append(record)
      } else {
        result.skippedRecords += 1
      }
      return true
    }
    return result
  }
}
