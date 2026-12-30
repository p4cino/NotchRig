import Foundation

/// Where a usage record came from. One case per local log format; a new source adds one.
enum UsageSourceID: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
  case antigravity

  var id: Self { self }

  var title: String {
    switch self {
    case .antigravity: "Antigravity"
    }
  }
}

/// A calendar day, in the time zone that was current when it was computed.
struct UsageDay: Hashable, Comparable, Codable, Sendable, CustomStringConvertible {
  let year: Int
  let month: Int
  let day: Int

  init(year: Int, month: Int, day: Int) {
    self.year = year
    self.month = month
    self.day = day
  }

  init(_ date: Date, calendar: Calendar) {
    let parts = calendar.dateComponents([.year, .month, .day], from: date)
    self.init(year: parts.year ?? 1970, month: parts.month ?? 1, day: parts.day ?? 1)
  }

  static func < (lhs: Self, rhs: Self) -> Bool {
    (lhs.year, lhs.month, lhs.day) < (rhs.year, rhs.month, rhs.day)
  }

  /// `yyyy-MM-dd`.
  var description: String {
    let pad = { (value: Int, width: Int) -> String in
      let text = String(value)
      return String(repeating: "0", count: max(width - text.count, 0)) + text
    }
    return "\(pad(year, 4))-\(pad(month, 2))-\(pad(day, 2))"
  }
}

/// A stable, one-way 64-bit digest (FNV-1a) of text, in hex. It keeps session and record
/// identifiers out of the cache and the screen while still letting equal inputs be recognised.
/// It is not a security boundary: the inputs it is used for are opaque ids, not secrets.
enum UsageHash {
  static func hex(_ text: String) -> String {
    var hash: UInt64 = 0xCBF2_9CE4_8422_2325
    for byte in text.utf8 {
      hash ^= UInt64(byte)
      hash = hash &* 0x0000_0100_0000_01B3
    }
    let digits = String(hash, radix: 16)
    return String(repeating: "0", count: 16 - digits.count) + digits
  }
}

/// One model response: only counters, the model name, a time and two hashed identifiers. No text
/// of any conversation, no file path and no prompt ever reaches this type.
struct UsageRecord: Hashable, Codable, Sendable {
  /// No counter is larger than this. A response does not have ten billion tokens, and a larger
  /// number is corruption, which must not overflow a sum later.
  static let maximumCounter = 10_000_000_000
  /// 2100-01-01. Later times are corruption too.
  static let maximumTimestamp = 4_102_444_800

  /// Stable per response and per source, so the same response read twice counts once.
  let id: String
  let source: UsageSourceID
  /// The name as the source wrote it. `ModelPriceResolver` turns it into a price.
  let model: String
  /// Seconds since 1970.
  let timestamp: Int
  /// Hash of the conversation or session this response belongs to.
  let session: String
  /// Prompt tokens that were not served from a cache.
  var uncachedInput = 0
  /// Prompt tokens served from a cache.
  var cachedInput = 0
  /// Prompt tokens written to a cache (the five-minute rate unless `cacheCreation1h` says so).
  var cacheCreation = 0
  /// The part of `cacheCreation` written at the one-hour rate.
  var cacheCreation1h = 0
  /// Generated tokens that are not reasoning.
  var output = 0
  /// Reasoning tokens. They bill as output.
  var reasoning = 0

  var date: Date { Date(timeIntervalSince1970: TimeInterval(timestamp)) }

  /// Every token this record counts.
  var totalTokens: Int { uncachedInput + cachedInput + cacheCreation + output + reasoning }

  /// The size of the prompt, which decides a long-context price tier.
  var promptTokens: Int { uncachedInput + cachedInput + cacheCreation }

  enum CodingKeys: String, CodingKey {
    case id
    case source = "src"
    case model = "m"
    case timestamp = "t"
    case session = "s"
    case uncachedInput = "u"
    case cachedInput = "c"
    case cacheCreation = "w"
    case cacheCreation1h = "w1"
    case output = "o"
    case reasoning = "r"
  }

  init(
    id: String, source: UsageSourceID, model: String, timestamp: Int, session: String,
    uncachedInput: Int = 0, cachedInput: Int = 0, cacheCreation: Int = 0,
    cacheCreation1h: Int = 0, output: Int = 0, reasoning: Int = 0
  ) {
    self.id = id
    self.source = source
    self.model = model
    self.timestamp = min(max(timestamp, 0), Self.maximumTimestamp)
    self.session = session
    self.uncachedInput = Self.clamped(uncachedInput)
    self.cachedInput = Self.clamped(cachedInput)
    self.cacheCreation = Self.clamped(cacheCreation)
    self.cacheCreation1h = min(Self.clamped(cacheCreation1h), self.cacheCreation)
    self.output = Self.clamped(output)
    self.reasoning = Self.clamped(reasoning)
  }

  private static func clamped(_ value: Int) -> Int {
    min(max(value, 0), maximumCounter)
  }

  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      id: try container.decode(String.self, forKey: .id),
      source: try container.decode(UsageSourceID.self, forKey: .source),
      model: try container.decode(String.self, forKey: .model),
      timestamp: try container.decode(Int.self, forKey: .timestamp),
      session: try container.decode(String.self, forKey: .session),
      uncachedInput: try container.decodeIfPresent(Int.self, forKey: .uncachedInput) ?? 0,
      cachedInput: try container.decodeIfPresent(Int.self, forKey: .cachedInput) ?? 0,
      cacheCreation: try container.decodeIfPresent(Int.self, forKey: .cacheCreation) ?? 0,
      cacheCreation1h: try container.decodeIfPresent(Int.self, forKey: .cacheCreation1h) ?? 0,
      output: try container.decodeIfPresent(Int.self, forKey: .output) ?? 0,
      reasoning: try container.decodeIfPresent(Int.self, forKey: .reasoning) ?? 0)
  }

  func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(id, forKey: .id)
    try container.encode(source, forKey: .source)
    try container.encode(model, forKey: .model)
    try container.encode(timestamp, forKey: .timestamp)
    try container.encode(session, forKey: .session)
    // Zero counters are left out: most records have no cache writes or reasoning.
    if uncachedInput != 0 { try container.encode(uncachedInput, forKey: .uncachedInput) }
    if cachedInput != 0 { try container.encode(cachedInput, forKey: .cachedInput) }
    if cacheCreation != 0 { try container.encode(cacheCreation, forKey: .cacheCreation) }
    if cacheCreation1h != 0 { try container.encode(cacheCreation1h, forKey: .cacheCreation1h) }
    if output != 0 { try container.encode(output, forKey: .output) }
    if reasoning != 0 { try container.encode(reasoning, forKey: .reasoning) }
  }
}

/// One cell of the statistics: a day, a source and a model.
struct UsageBucketKey: Hashable, Comparable, Sendable {
  let day: UsageDay
  let source: UsageSourceID
  let model: String

  static func < (lhs: Self, rhs: Self) -> Bool {
    (lhs.day, lhs.source.rawValue, lhs.model) < (rhs.day, rhs.source.rawValue, rhs.model)
  }
}

/// What a price category cost, in USD.
struct UsageCategoryCost: Equatable, Sendable {
  var input = 0.0
  var cacheRead = 0.0
  var cacheWrite = 0.0
  var output = 0.0

  var total: Double { input + cacheRead + cacheWrite + output }

  static func += (lhs: inout Self, rhs: Self) {
    lhs.input += rhs.input
    lhs.cacheRead += rhs.cacheRead
    lhs.cacheWrite += rhs.cacheWrite
    lhs.output += rhs.output
  }
}

/// The sums of one `UsageBucketKey`.
struct UsageBucket: Equatable, Sendable {
  var uncachedInput = 0
  var cachedInput = 0
  var cacheCreation = 0
  var output = 0
  var reasoning = 0
  /// Only the records that have a price add to this. A record without one is counted in
  /// `unpricedRecords`, never as zero dollars.
  var costUsd = 0.0
  /// What the cache saved against paying the full input price for those tokens.
  var cacheSavingsUsd = 0.0
  var categoryCost = UsageCategoryCost()
  var records = 0
  var unpricedRecords = 0
  var unpricedTokens = 0
  /// Hashed session ids, so `sessions` stays right when buckets are merged.
  var sessionIDs: Set<String> = []

  var sessions: Int { sessionIDs.count }
  var totalTokens: Int { uncachedInput + cachedInput + cacheCreation + output + reasoning }
  var isFullyUnpriced: Bool { records > 0 && unpricedRecords == records }
  var hasUnpriced: Bool { unpricedRecords > 0 }

  mutating func merge(_ other: Self) {
    uncachedInput += other.uncachedInput
    cachedInput += other.cachedInput
    cacheCreation += other.cacheCreation
    output += other.output
    reasoning += other.reasoning
    costUsd += other.costUsd
    cacheSavingsUsd += other.cacheSavingsUsd
    categoryCost += other.categoryCost
    records += other.records
    unpricedRecords += other.unpricedRecords
    unpricedTokens += other.unpricedTokens
    sessionIDs.formUnion(other.sessionIDs)
  }
}
