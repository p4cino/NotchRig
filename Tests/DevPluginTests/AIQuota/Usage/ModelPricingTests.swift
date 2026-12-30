import Foundation
import Testing

@testable import PluginAIQuota

@Suite("ModelPricing")
struct ModelPricingTests {
  private func parse(_ json: String) throws -> ModelPriceTable {
    try ModelPriceTable.parse(litellm: Data(json.utf8))
  }

  // MARK: Table

  @Test func parsesTheFieldsTheCalculatorNeeds() throws {
    let table = try parse(
      """
      {"claude-x":{"litellm_provider":"anthropic","mode":"chat","input_cost_per_token":3e-6,
      "output_cost_per_token":1.5e-5,"cache_read_input_token_cost":3e-7,
      "cache_creation_input_token_cost":3.75e-6,"cache_creation_input_token_cost_above_1hr":6e-6,
      "search_context_cost_per_query":{"a":0.01},"max_input_tokens":200000}}
      """)
    let price = try #require(table.models["claude-x"])
    #expect(price.input == 3e-6)
    #expect(price.output == 1.5e-5)
    #expect(price.cacheRead == 3e-7)
    #expect(price.cacheWrite == 3.75e-6)
    #expect(price.cacheWrite1h == 6e-6)
    #expect(price.longContext == nil)
  }

  @Test func readsTheTwoHundredAndTheTwoSeventyTwoThousandTiers() throws {
    let table = try parse(
      """
      {"a":{"litellm_provider":"gemini","mode":"chat","input_cost_per_token":1e-6,
      "output_cost_per_token":2e-6,"input_cost_per_token_above_200k_tokens":2e-6,
      "output_cost_per_token_above_200k_tokens":3e-6,"cache_read_input_token_cost_above_200k_tokens":5e-7},
      "b":{"litellm_provider":"openai","mode":"responses","input_cost_per_token":1e-6,
      "output_cost_per_token":2e-6,"input_cost_per_token_above_272k_tokens":4e-6,
      "output_cost_per_token_above_272k_tokens":6e-6}}
      """)
    #expect(table.models["a"]?.longContext?.threshold == 200_000)
    #expect(table.models["a"]?.longContext?.input == 2e-6)
    #expect(table.models["a"]?.longContext?.cacheRead == 5e-7)
    #expect(table.models["b"]?.longContext?.threshold == 272_000)
    #expect(table.models["b"]?.longContext?.output == 6e-6)
  }

  @Test func anEntryWithAWrongTypeIsDroppedAndTheRestKept() throws {
    let table = try parse(
      """
      {"bad":{"litellm_provider":"openai","mode":"chat","input_cost_per_token":"cheap",
      "output_cost_per_token":1e-6},
      "good":{"litellm_provider":"openai","mode":"chat","input_cost_per_token":1e-6,
      "output_cost_per_token":2e-6}}
      """)
    #expect(Set(table.models.keys) == ["good"])
  }

  @Test func aPriceThatNoRealModelHasIsDropped() throws {
    // One cent per token is ten thousand dollars per million tokens.
    let table = try parse(
      """
      {"inflated":{"litellm_provider":"openai","mode":"chat","input_cost_per_token":0.01,
      "output_cost_per_token":0.01},
      "dear":{"litellm_provider":"openai","mode":"chat","input_cost_per_token":0.0006,
      "output_cost_per_token":0.0006}}
      """)
    #expect(Set(table.models.keys) == ["dear"])
  }

  @Test func negativeNonFiniteAndAbsurdPricesAreDropped() throws {
    let table = try parse(
      """
      {"neg":{"litellm_provider":"openai","mode":"chat","input_cost_per_token":-1e-6,
      "output_cost_per_token":1e-6},
      "huge":{"litellm_provider":"openai","mode":"chat","input_cost_per_token":50,
      "output_cost_per_token":1e-6},
      "badcache":{"litellm_provider":"openai","mode":"chat","input_cost_per_token":1e-6,
      "output_cost_per_token":1e-6,"cache_read_input_token_cost":-5},
      "ok":{"litellm_provider":"openai","mode":"chat","input_cost_per_token":1e-6,
      "output_cost_per_token":1e-6}}
      """)
    #expect(Set(table.models.keys) == ["ok"])
  }

  @Test func aModelWithoutAnyPriceStaysOutOfTheTable() throws {
    let table = try parse(
      """
      {"free":{"litellm_provider":"openai","mode":"chat","input_cost_per_token":0,
      "output_cost_per_token":0},
      "none":{"litellm_provider":"openai","mode":"chat"},
      "ok":{"litellm_provider":"openai","mode":"chat","input_cost_per_token":1e-6,
      "output_cost_per_token":1e-6}}
      """)
    #expect(Set(table.models.keys) == ["ok"])
  }

  @Test func onlyChatModelsOfKnownProvidersAreKept() throws {
    let table = try parse(
      """
      {"emb":{"litellm_provider":"openai","mode":"embedding","input_cost_per_token":1e-7,
      "output_cost_per_token":0},
      "img":{"litellm_provider":"openai","mode":"image_generation","input_cost_per_token":1e-6,
      "output_cost_per_token":1e-6},
      "other":{"litellm_provider":"somewhere_else","mode":"chat","input_cost_per_token":1e-6,
      "output_cost_per_token":1e-6},
      "ok":{"litellm_provider":"xai","mode":"chat","input_cost_per_token":1e-6,
      "output_cost_per_token":1e-6}}
      """)
    #expect(Set(table.models.keys) == ["ok"])
  }

  @Test(arguments: ["[]", "\"text\"", "null", "42", "{\"a\":", ""])
  func dataThatIsNotATableIsRejected(json: String) {
    #expect(throws: ModelPriceTable.ParseError.notATable) { try parse(json) }
  }

  @Test func aTableWithoutAUsableModelIsRejected() {
    #expect(throws: ModelPriceTable.ParseError.empty) { try parse("{}") }
    #expect(throws: ModelPriceTable.ParseError.empty) {
      try parse("{\"sample_spec\":{\"mode\":\"chat\"}}")
    }
  }

  @Test func theBundledSnapshotIsUsableAndSmall() {
    let table = ModelPriceTable.bundled()
    #expect(table.models.count > 100)
    #expect(BundledPriceSnapshot.json.utf8.count < 300_000)
    #expect(BundledPriceSnapshot.date.count == 10)
    let resolver = ModelPriceResolver(table: table)
    for name in [
      "claude-sonnet-4-5", "claude-sonnet-4-5-20250929", "gpt-5", "gemini-2.5-pro",
      "gemini/gemini-2.5-flash", "deepseek-chat",
    ] {
      #expect(resolver.price(for: name) != nil, "\(name)")
    }
  }

  @Test func everyBundledPriceIsSane() {
    for (name, price) in ModelPriceTable.bundled().models {
      #expect(price.isSane, "\(name)")
      #expect(price.input > 0 || price.output > 0, "\(name)")
    }
  }

  // MARK: Names

  @Test func canonicalNamesDropPrefixesBracketsAndVersions() {
    #expect(ModelNameNormalizer.canonical("Anthropic/Claude-Sonnet-4-5") == "claude-sonnet-4-5")
    #expect(
      ModelNameNormalizer.canonical("openrouter/anthropic/claude-3.5-sonnet") == "claude-3.5-sonnet"
    )
    #expect(ModelNameNormalizer.canonical("claude-opus-4-5[1m]") == "claude-opus-4-5")
    #expect(
      ModelNameNormalizer.canonical("vertex_ai/claude-opus-4-5@20251101") == "claude-opus-4-5")
    #expect(
      ModelNameNormalizer.canonical("us.anthropic.claude-3-5-sonnet-20241022-v2:0")
        == "claude-3-5-sonnet-20241022")
    #expect(ModelNameNormalizer.canonical("  GPT-5  ") == "gpt-5")
  }

  @Test func datesAreStrippedOnlyWhenTheyAreDates() {
    #expect(ModelNameNormalizer.withoutDate("claude-sonnet-4-5-20250929") == "claude-sonnet-4-5")
    #expect(ModelNameNormalizer.withoutDate("gpt-5-2025-08-07") == "gpt-5")
    #expect(ModelNameNormalizer.withoutDate("claude-opus-5-5") == "claude-opus-5-5")
    #expect(ModelNameNormalizer.withoutDate("gemini-2.0-flash-001") == "gemini-2.0-flash-001")
  }

  @Test func theDisplayNameGroupsSnapshotsOfOneModel() {
    #expect(
      ModelNameNormalizer.displayName("claude-sonnet-4-5-20250929")
        == ModelNameNormalizer.displayName("Anthropic/claude-sonnet-4-5"))
    #expect(ModelNameNormalizer.displayName("") == "unknown")
  }

  // MARK: Resolver

  @Test func resolvesExactNamesAndNormalisedOnes() {
    let resolver = ModelPriceResolver(table: aiUsageTable())
    #expect(resolver.price(for: "claude-sonnet-4-5")?.input == 3e-6)
    #expect(resolver.price(for: "Claude-Sonnet-4-5")?.input == 3e-6)
    #expect(resolver.price(for: "anthropic/claude-sonnet-4-5-20250929")?.input == 3e-6)
    #expect(resolver.price(for: "claude-sonnet-4.5")?.input == 3e-6)
    #expect(resolver.price(for: "claude-sonnet-4-5-thinking")?.input == 3e-6)
    #expect(resolver.price(for: "claude-sonnet-4-5-latest")?.input == 3e-6)
  }

  @Test func aDatedEntryAnswersForTheUndatedName() {
    let resolver = ModelPriceResolver(table: aiUsageTable())
    #expect(resolver.price(for: "claude-opus-4-5")?.input == 5e-6)
    #expect(resolver.price(for: "claude-opus-4-5-20251101")?.input == 5e-6)
  }

  @Test func aProviderPrefixOfTheTableIsDropped() {
    let resolver = ModelPriceResolver(table: aiUsageTable())
    #expect(resolver.price(for: "gemini-2.5-pro")?.input == 1.25e-6)
    #expect(resolver.price(for: "gemini-2-5-pro")?.input == 1.25e-6)
  }

  @Test func aBareEntryBeatsAResellersEntryOfTheSameName() {
    let resolver = ModelPriceResolver(table: aiUsageTable())
    #expect(resolver.price(for: "claude-sonnet-4-5")?.input == 3e-6)  // not the vertex 99e-6
  }

  @Test func anUnknownModelIsUnpricedNeverGuessed() {
    let resolver = ModelPriceResolver(table: aiUsageTable())
    #expect(resolver.price(for: "claude-sonnet-4") == nil)
    #expect(resolver.price(for: "claude-sonnet-4-5-mini") == nil)
    #expect(resolver.price(for: "antigravity-m556") == nil)
    #expect(resolver.price(for: "") == nil)
  }

  @Test func anAliasMapsAnUnknownNameToAPricedModel() {
    let resolver = ModelPriceResolver(
      table: aiUsageTable(), aliases: ["Antigravity-M556": "gemini-2.5-pro"])
    #expect(resolver.price(for: "antigravity-m556")?.input == 1.25e-6)
    #expect(resolver.price(for: "ANTIGRAVITY-M556")?.input == 1.25e-6)
  }

  @Test func anAliasToAnUnknownModelLeavesItUnpriced() {
    let resolver = ModelPriceResolver(
      table: aiUsageTable(), aliases: ["antigravity-m556": "no-such-model"])
    #expect(resolver.price(for: "antigravity-m556") == nil)
  }

  @Test func anAliasTakesPrecedenceOverTheTableForTheSameName() {
    let resolver = ModelPriceResolver(
      table: aiUsageTable(), aliases: ["claude-sonnet-4-5": "claude-opus-4-5"])
    #expect(resolver.price(for: "claude-sonnet-4-5")?.input == 5e-6)
  }

  @Test func aliasesDoNotChain() {
    let resolver = ModelPriceResolver(
      table: aiUsageTable(), aliases: ["a": "b", "b": "claude-sonnet-4-5"])
    #expect(resolver.price(for: "a") == nil)
    #expect(resolver.price(for: "b")?.input == 3e-6)
  }
}
