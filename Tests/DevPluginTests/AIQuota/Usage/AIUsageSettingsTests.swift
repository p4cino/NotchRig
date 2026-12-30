import Foundation
import Testing

@testable import PluginAIQuota

@Suite("AIUsageSettings")
struct AIUsageSettingsTests {
  @Test func everythingIsOffByDefault() {
    let settings = AIUsageSettings()
    #expect(!settings.tracksLocalUsage)
    #expect(!settings.refreshesPricesOnline)
    #expect(settings.retentionDays == 92)
    #expect(settings.modelAliasText.isEmpty)
    #expect(settings.aliases.isEmpty)
  }

  @Test func theQuotaConfigurationDefaultsUsageToOff() {
    #expect(AIQuotaConfiguration().usage == AIUsageSettings())
  }

  @Test func aConfigurationFromBeforeUsageExistedStillLoads() throws {
    let data = Data("{\"refreshInterval\":600,\"warningThreshold\":70}".utf8)
    let configuration = try JSONDecoder().decode(AIQuotaConfiguration.self, from: data)
    #expect(configuration.refreshInterval == 600)
    #expect(configuration.usage == AIUsageSettings())
  }

  @Test func retentionIsClamped() throws {
    var settings = AIUsageSettings()
    settings.retentionDays = 1
    #expect(settings.retentionDays == 7)
    settings.retentionDays = 10_000
    #expect(settings.retentionDays == 365)
    let decoded = try JSONDecoder().decode(
      AIUsageSettings.self, from: Data("{\"retentionDays\":-5}".utf8))
    #expect(decoded.retentionDays == 7)
  }

  @Test func damagedFieldsFallBackToTheDefaults() throws {
    let data = Data(
      "{\"tracksLocalUsage\":\"yes\",\"refreshesPricesOnline\":1,\"retentionDays\":\"x\",\"modelAliasText\":5}"
        .utf8)
    #expect(try JSONDecoder().decode(AIUsageSettings.self, from: data) == AIUsageSettings())
  }

  @Test func theSettingsRoundTrip() throws {
    var settings = AIUsageSettings()
    settings.tracksLocalUsage = true
    settings.refreshesPricesOnline = true
    settings.retentionDays = 30
    settings.modelAliasText = "a = b"
    let decoded = try JSONDecoder().decode(
      AIUsageSettings.self, from: JSONEncoder().encode(settings))
    #expect(decoded == settings)
  }

  @Test func aliasLinesAreParsedAndJunkIgnored() {
    var settings = AIUsageSettings()
    settings.modelAliasText = """
      antigravity-m556 = gemini-2.5-pro
        spaced name   =   claude-sonnet-4-5  
      # a comment = ignored
      no separator here

      = missing name
      missing target =
      a = b = c
      """
    #expect(
      settings.aliases == [
        "antigravity-m556": "gemini-2.5-pro", "spaced name": "claude-sonnet-4-5", "a": "b = c",
      ])
  }

  @Test func aliasesAreBoundedInNumberAndLength() {
    var settings = AIUsageSettings()
    settings.modelAliasText = (0..<500).map { "m\($0) = gpt-5" }.joined(separator: "\n")
    #expect(settings.aliases.count <= AIUsageSettings.maximumAliases)
    settings.modelAliasText = String(repeating: "x", count: 10_000)
    #expect(settings.modelAliasText.count == AIUsageSettings.maximumAliasText)
    settings.modelAliasText = String(repeating: "a", count: 101) + " = b"
    #expect(settings.aliases.isEmpty)
  }
}
