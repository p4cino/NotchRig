import Foundation

/// The price of one model, in USD per token, as the LiteLLM table states it.
struct ModelPrice: Equatable, Codable, Sendable {
  /// What a prompt larger than `threshold` tokens costs instead, for the whole request. LiteLLM
  /// names these `..._above_200k_tokens` and `..._above_272k_tokens`.
  struct LongContextTier: Equatable, Codable, Sendable {
    var threshold: Int
    var input: Double
    var output: Double
    var cacheRead: Double?
    var cacheWrite: Double?
  }

  var input: Double
  var output: Double
  /// `nil` when the provider has no cache price: cached tokens then cost the normal input price.
  var cacheRead: Double?
  /// The five-minute cache-write price. `nil` when there is none: such tokens cost the input price.
  var cacheWrite: Double?
  /// The one-hour cache-write price. `nil` falls back to `cacheWrite`.
  var cacheWrite1h: Double?
  var longContext: LongContextTier?

  /// Every number is finite, not negative and not absurd. Applied to a table that was read back
  /// from disk, where the file may have been edited.
  var isSane: Bool {
    let numbers: [Double?] = [
      input, output, cacheRead, cacheWrite, cacheWrite1h, longContext?.input, longContext?.output,
      longContext?.cacheRead, longContext?.cacheWrite,
    ]
    let limit = ModelPriceTable.maximumPricePerToken
    return numbers.allSatisfy { value in value.map { $0.isFinite && $0 >= 0 && $0 <= limit } ?? true
    }
      && (longContext?.threshold ?? 1) > 0
  }
}

/// What the table holds for the models the plugin can price.
///
/// The table is a plain dictionary from a model name, as LiteLLM spells it, to its price. Parsing
/// is strict about the shape (a JSON object) and lenient about single entries: an entry whose
/// numbers are not finite, negative or absurd is dropped, and the rest are kept.
struct ModelPriceTable: Equatable, Sendable {
  /// The providers whose entries are kept. They are the ones the usage sources can name.
  static let allowedProviders: Set<String> = [
    "anthropic", "openai", "gemini", "vertex_ai-language-models", "xai", "deepseek", "mistral",
  ]
  /// The dearest model in the table costs well under a tenth of this. More is not a price, it is a
  /// corrupted or inflated number.
  static let maximumPricePerToken = 0.001
  static let maximumEntries = 20_000

  /// Entries by the model name as LiteLLM spells it, such as `claude-sonnet-4-5` or
  /// `gemini/gemini-2.5-pro`.
  let models: [String: ModelPrice]

  init(models: [String: ModelPrice] = [:]) {
    self.models = models
  }

  enum ParseError: Error, Equatable {
    case notATable
    case empty
  }

  /// One entry of the table, with every field optional. Unknown fields are ignored.
  private struct Entry: Decodable {
    var provider: String?
    var mode: String?
    var input: Double?
    var output: Double?
    var cacheRead: Double?
    var cacheWrite: Double?
    var cacheWrite1h: Double?
    var input200k: Double?
    var output200k: Double?
    var cacheRead200k: Double?
    var cacheWrite200k: Double?
    var input272k: Double?
    var output272k: Double?
    var cacheRead272k: Double?
    var cacheWrite272k: Double?

    enum CodingKeys: String, CodingKey {
      case provider = "litellm_provider"
      case mode = "mode"
      case input = "input_cost_per_token"
      case output = "output_cost_per_token"
      case cacheRead = "cache_read_input_token_cost"
      case cacheWrite = "cache_creation_input_token_cost"
      case cacheWrite1h = "cache_creation_input_token_cost_above_1hr"
      case input200k = "input_cost_per_token_above_200k_tokens"
      case output200k = "output_cost_per_token_above_200k_tokens"
      case cacheRead200k = "cache_read_input_token_cost_above_200k_tokens"
      case cacheWrite200k = "cache_creation_input_token_cost_above_200k_tokens"
      case input272k = "input_cost_per_token_above_272k_tokens"
      case output272k = "output_cost_per_token_above_272k_tokens"
      case cacheRead272k = "cache_read_input_token_cost_above_272k_tokens"
      case cacheWrite272k = "cache_creation_input_token_cost_above_272k_tokens"
    }
  }

  /// An entry that may be malformed. A bad entry must not take the whole table down.
  private struct LossyEntry: Decodable {
    let entry: Entry?

    init(from decoder: any Decoder) throws {
      entry = try? Entry(from: decoder)
    }
  }

  /// Reads a LiteLLM table (or a subset of it in the same shape). Throws `ParseError` when the
  /// data is not a JSON object or holds no usable chat model.
  static func parse(litellm data: Data) throws -> Self {
    let raw: [String: LossyEntry]
    do {
      raw = try JSONDecoder().decode([String: LossyEntry].self, from: data)
    } catch {
      throw ParseError.notATable
    }
    var models: [String: ModelPrice] = [:]
    for (name, lossy) in raw {
      guard models.count < maximumEntries, name.utf8.count <= 200, let entry = lossy.entry,
        let provider = entry.provider, allowedProviders.contains(provider),
        entry.mode == "chat" || entry.mode == "responses",
        let price = price(from: entry)
      else { continue }
      models[name] = price
    }
    guard !models.isEmpty else { throw ParseError.empty }
    return Self(models: models)
  }

  private static func price(from entry: Entry) -> ModelPrice? {
    guard let input = valid(entry.input),
      let output = valid(entry.output),
      // A model with no price at all must stay "unpriced", not become free.
      input > 0 || output > 0
    else { return nil }
    // Optional fields that are present but invalid make the entry unusable: a wrong cache price
    // would silently misprice every cached token.
    let optionals: [Double?] = [
      entry.cacheRead, entry.cacheWrite,
      entry.cacheWrite1h,
      entry.input200k, entry.output200k,
      entry.cacheRead200k,
      entry.cacheWrite200k,
      entry.input272k, entry.output272k,
      entry.cacheRead272k,
      entry.cacheWrite272k,
    ]
    guard optionals.allSatisfy({ $0 == nil || valid($0) != nil }) else { return nil }

    var tier: ModelPrice.LongContextTier?
    if let tierInput = entry.input200k,
      let tierOutput = entry.output200k
    {
      tier = .init(
        threshold: 200_000, input: tierInput, output: tierOutput,
        cacheRead: entry.cacheRead200k,
        cacheWrite: entry.cacheWrite200k)
    } else if let tierInput = entry.input272k,
      let tierOutput = entry.output272k
    {
      tier = .init(
        threshold: 272_000, input: tierInput, output: tierOutput,
        cacheRead: entry.cacheRead272k,
        cacheWrite: entry.cacheWrite272k)
    }
    return ModelPrice(
      input: input, output: output, cacheRead: entry.cacheRead,
      cacheWrite: entry.cacheWrite,
      cacheWrite1h: entry.cacheWrite1h, longContext: tier)
  }

  private static func valid(_ value: Double?) -> Double? {
    guard let value, value.isFinite, value >= 0, value <= maximumPricePerToken else { return nil }
    return value
  }

  /// The snapshot that ships with the app.
  static func bundled() -> Self {
    (try? parse(litellm: Data(BundledPriceSnapshot.json.utf8))) ?? Self()
  }
}

/// Turns the name a source wrote into the name the price table uses.
enum ModelNameNormalizer {
  /// Provider and router prefixes that are not part of a model's name.
  private static let regionPrefixes = ["us.", "eu.", "apac.", "global.", "jp.", "au."]
  private static let vendorPrefixes = ["anthropic.", "meta.", "mistral.", "amazon.", "google."]

  /// Lower case, without paths (`openrouter/anthropic/x` is `x`), regions, bracket notes such as
  /// `[1m]`, a Bedrock version suffix, and `@date`. A date suffix stays: see `withoutDate`.
  static func canonical(_ raw: String) -> String {
    var name = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if let bracket = name.firstIndex(of: "[") { name = String(name[..<bracket]) }
    if let slash = name.lastIndex(of: "/") { name = String(name[name.index(after: slash)...]) }
    if let at = name.firstIndex(of: "@") { name = String(name[..<at]) }
    for prefix in regionPrefixes where name.hasPrefix(prefix) {
      name = String(name.dropFirst(prefix.count))
    }
    for prefix in vendorPrefixes where name.hasPrefix(prefix) {
      name = String(name.dropFirst(prefix.count))
    }
    // Bedrock: `claude-3-5-sonnet-20241022-v2:0`.
    if let range = name.range(of: #"-v\d+:\d+$"#, options: .regularExpression) {
      name.removeSubrange(range)
    }
    return name
  }

  /// `claude-sonnet-4-5-20250929` and `gpt-5-2025-08-07` without the date, or `name` itself.
  static func withoutDate(_ name: String) -> String {
    for pattern in [#"-\d{8}$"#, #"-\d{4}-\d{2}-\d{2}$"#] {
      if let range = name.range(of: pattern, options: .regularExpression) {
        return String(name[..<range.lowerBound])
      }
    }
    return name
  }

  /// The form that is shown and that buckets are grouped by: canonical, and without a date, so two
  /// snapshots of one model are one row.
  static func displayName(_ raw: String) -> String {
    let name = withoutDate(canonical(raw))
    return name.isEmpty ? "unknown" : name
  }
}

/// Finds the price of a model name, through the user's aliases and a few safe normalisations.
///
/// It never guesses by similarity: `gpt-5-mini` does not fall back to `gpt-5`. A name it cannot
/// place exactly is unpriced, and the interface says so.
struct ModelPriceResolver: Sendable {
  private let byName: [String: ModelPrice]
  private let aliases: [String: String]

  /// `aliases` maps a model name (any spelling) to the name of a priced model.
  init(table: ModelPriceTable, aliases: [String: String] = [:]) {
    var index: [String: ModelPrice] = [:]
    // Entries with a provider prefix lose it. When two entries then share a name the first in
    // this order wins, so a direct provider beats a reseller.
    for name in table.models.keys.sorted(by: Self.isPreferred) {
      guard let price = table.models[name] else { continue }
      let key = ModelNameNormalizer.canonical(name)
      if index[key] == nil { index[key] = price }
    }
    // A name that only exists with a date answers for the undated name too, newest date first.
    for name in index.keys.sorted(by: >) {
      let undated = ModelNameNormalizer.withoutDate(name)
      if undated != name, index[undated] == nil, let price = index[name] { index[undated] = price }
    }
    // `gemini-2.5-pro` also answers to `gemini-2-5-pro`, which some tools write.
    for name in index.keys.sorted() {
      let dashed = name.replacingOccurrences(of: ".", with: "-")
      if dashed != name, index[dashed] == nil, let price = index[name] { index[dashed] = price }
    }
    byName = index
    var normalized: [String: String] = [:]
    for (from, to) in aliases {
      let key = ModelNameNormalizer.displayName(from)
      if !key.isEmpty, key != "unknown" { normalized[key] = to }
    }
    self.aliases = normalized
  }

  /// Bare names first, then by name, so `claude-x` beats `vertex_ai/claude-x`.
  private static func isPreferred(_ lhs: String, _ rhs: String) -> Bool {
    let (left, right) = (lhs.contains("/"), rhs.contains("/"))
    if left != right { return !left }
    return lhs < rhs
  }

  /// The price for `model`, or `nil` when the name is unknown to the table and to the aliases.
  func price(for model: String) -> ModelPrice? {
    if let alias = aliases[ModelNameNormalizer.displayName(model)], let price = lookup(alias) {
      return price
    }
    return lookup(model)
  }

  private func lookup(_ model: String) -> ModelPrice? {
    let canonical = ModelNameNormalizer.canonical(model)
    guard !canonical.isEmpty else { return nil }
    var candidates = [canonical, ModelNameNormalizer.withoutDate(canonical)]
    if canonical.hasSuffix("-latest") { candidates.append(String(canonical.dropLast(7))) }
    if canonical.hasSuffix("-thinking") { candidates.append(String(canonical.dropLast(9))) }
    // `claude-3.5-sonnet` and `claude-3-5-sonnet` are the same model.
    candidates += candidates.map { $0.replacingOccurrences(of: ".", with: "-") }
    for candidate in candidates {
      if let price = byName[candidate] { return price }
    }
    return nil
  }
}
