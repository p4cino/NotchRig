import Foundation
import NotchPluginSDK
import Testing

@testable import PluginAIQuota

struct AIQuotaConfigurationTests {
  @Test func defaultsPollEveryFiveMinutesAndWarnAtEightyPercent() {
    let configuration = AIQuotaConfiguration()
    #expect(configuration.refreshInterval == 300)
    #expect(configuration.interval == 300)
    #expect(configuration.warningThreshold == 80)
    #expect(configuration.readyProviders.isEmpty)
    #expect(QuotaProviderID.allCases.allSatisfy { configuration.readiness(of: $0) != .ready })
  }

  @Test func theIntervalAndThresholdStayInTheirRanges() {
    var configuration = AIQuotaConfiguration()
    configuration.refreshInterval = 5
    #expect(configuration.refreshInterval == 300)
    configuration.refreshInterval = 999_999
    #expect(configuration.refreshInterval == 3600)
    configuration.warningThreshold = 10
    #expect(configuration.warningThreshold == 50)
    configuration.warningThreshold = 500
    #expect(configuration.warningThreshold == 99)
  }

  @Test func damagedPersistedValuesFallBackOneByOne() throws {
    let json = """
      {"refreshInterval":"soon","warningThreshold":3,
       "claude":{"isEnabled":true,"hasCredential":true,"monthlyBudgetUSD":-5},
       "copilot":"nonsense","codex":{"isEnabled":true,"logDirectory":42},
       "cursor":{"isEnabled":true,"projectsDirectory":99,"monthlyTokenBudget":-10,
                 "useEnterpriseSnapshotFallback":"yes","snapshotMaxAgeHours":999},"future":1}
      """
    let configuration = try JSONDecoder().decode(AIQuotaConfiguration.self, from: Data(json.utf8))
    #expect(configuration.refreshInterval == 300)
    #expect(configuration.warningThreshold == 50)
    #expect(configuration.claude.isEnabled)
    #expect(configuration.claude.monthlyBudgetUSD == 0)
    #expect(configuration.copilot == CopilotSettings())
    #expect(configuration.codex.isEnabled)
    #expect(configuration.codex.logDirectory == "")
    #expect(configuration.cursor.isEnabled)
    #expect(configuration.cursor.projectsDirectory == "")
    #expect(configuration.cursor.monthlyTokenBudget == 0)
    #expect(!configuration.cursor.useEnterpriseSnapshotFallback)
    #expect(configuration.cursor.snapshotMaxAgeHours == 168)
  }

  @Test func roundTripsThroughJSON() throws {
    var configuration = quotaConfiguration(claude: true, copilot: true, codex: true, cursor: true)
    configuration.warningThreshold = 70
    configuration.copilot.billing = .premiumRequests
    configuration.cursor.useEnterpriseSnapshotFallback = true
    configuration.cursor.stateDatabasePath = "/tmp/state.vscdb"
    configuration.cursor.snapshotMaxAgeHours = 48
    let restored = try JSONDecoder().decode(
      AIQuotaConfiguration.self, from: JSONEncoder().encode(configuration))
    #expect(restored == configuration)
  }

  @Test func claudeNeedsAKeyAndABudget() {
    var configuration = AIQuotaConfiguration()
    #expect(configuration.readiness(of: .claude) == .disabled)
    configuration.claude.isEnabled = true
    #expect(configuration.readiness(of: .claude) == .needsSetup("an Admin API key"))
    configuration.claude.hasCredential = true
    #expect(configuration.readiness(of: .claude) == .needsSetup("a monthly budget"))
    configuration.claude.monthlyBudgetUSD = 50
    #expect(configuration.readiness(of: .claude) == .ready)
  }

  @Test func copilotNeedsNameTokenAndAllowance() {
    var configuration = AIQuotaConfiguration()
    configuration.copilot.isEnabled = true
    #expect(configuration.readiness(of: .copilot) == .needsSetup("your GitHub username"))
    configuration.copilot.username = "octocat"
    #expect(configuration.readiness(of: .copilot) == .needsSetup("a GitHub token"))
    configuration.copilot.hasCredential = true
    #expect(configuration.readiness(of: .copilot) == .needsSetup("the monthly allowance"))
    configuration.copilot.monthlyAllowance = 300
    #expect(configuration.readiness(of: .copilot) == .ready)
  }

  @Test func codexNeedsAFolderTheUserChose() {
    var configuration = AIQuotaConfiguration()
    configuration.codex.isEnabled = true
    #expect(configuration.readiness(of: .codex) == .needsSetup("the Codex log folder"))
    configuration.codex.logDirectory = "relative"
    #expect(configuration.readiness(of: .codex) == .needsSetup("the Codex log folder"))
    configuration.codex.logDirectory = "/Users/me/.codex/sessions"
    #expect(configuration.readiness(of: .codex) == .ready)
  }

  @Test func cursorNeedsAProjectsFolderOrOptInStateDatabase() {
    var configuration = AIQuotaConfiguration()
    #expect(configuration.readiness(of: .cursor) == .disabled)
    configuration.cursor.isEnabled = true
    #expect(configuration.readiness(of: .cursor) == .needsSetup("the Cursor projects folder"))
    configuration.cursor.useEnterpriseSnapshotFallback = true
    // Empty `stateDatabasePath` enables auto-detection.
    #expect(configuration.readiness(of: .cursor) == .ready)
    configuration.cursor.stateDatabasePath = "/tmp/state.sqlite"
    #expect(
      configuration.readiness(of: .cursor)
        == .needsSetup("the Cursor projects folder or a valid state.vscdb"))
    configuration.cursor.stateDatabasePath = "/tmp/state.vscdb"
    #expect(configuration.readiness(of: .cursor) == .ready)
    configuration.cursor.useEnterpriseSnapshotFallback = false
    #expect(configuration.readiness(of: .cursor) == .needsSetup("the Cursor projects folder"))
    configuration.cursor.projectsDirectory = "/Users/me/.cursor/projects"
    #expect(configuration.readiness(of: .cursor) == .ready)
  }

  @Test func unsupportedProvidersCanNeverBeReady() {
    let configuration = quotaConfiguration(claude: true, copilot: true, codex: true, cursor: true)
    #expect(configuration.readiness(of: .gemini) == .unsupported)
    #expect(configuration.readyProviders == [.claude, .cursor, .codex, .copilot])
  }

  @Test(arguments: ["a", "octocat", "Octo-Cat", "a1-b2", String(repeating: "a", count: 39)])
  func acceptsGitHubLogins(_ name: String) {
    #expect(CopilotSettings.isValidUsername(name))
  }

  @Test(arguments: [
    "", "-a", "a-", "a b", "a/b", "..", "a.b", "é", String(repeating: "a", count: 40),
  ])
  func rejectsEverythingElse(_ name: String) {
    #expect(!CopilotSettings.isValidUsername(name))
  }

  @Test(arguments: ["/Users/me/.codex/sessions", "/a"])
  func acceptsAbsolutePaths(_ path: String) {
    #expect(AIQuotaConfiguration.isUsableDirectory(path))
  }

  @Test(arguments: ["", "/", "relative", "~/x", "/a/../b", "/a\0b", "//"])
  func rejectsOtherPaths(_ path: String) {
    #expect(!AIQuotaConfiguration.isUsableDirectory(path))
  }

  @Test func validatesFilePathsAndOptionalExtensions() {
    #expect(
      AIQuotaConfiguration.isUsableFile(
        "/Users/me/Library/Application Support/Cursor/User/globalStorage/state.vscdb",
        expectedExtension: "vscdb"))
    #expect(
      !AIQuotaConfiguration.isUsableFile("/tmp/state.vscdb/", expectedExtension: "vscdb"))
    #expect(
      !AIQuotaConfiguration.isUsableFile("/tmp/state.sqlite", expectedExtension: "vscdb"))
    #expect(
      !AIQuotaConfiguration.isUsableFile("/tmp/../state.vscdb", expectedExtension: "vscdb"))
  }
}

struct QuotaProviderCatalogTests {
  @Test func everyProviderIsEitherSupportedWithASourceOrUnsupportedWithAReason() {
    #expect(QuotaProviderID.allCases.count == 5)
    for provider in QuotaProviderID.allCases {
      switch QuotaProviderCatalog.support(for: provider) {
      case .supported(let source, let caveat):
        #expect(!source.isEmpty && !caveat.isEmpty, "\(provider)")
      case .unsupported(let reason):
        #expect(reason.count > 40, "\(provider)")
      }
    }
  }

  @Test func shipsTheProvidersThatHaveALegitimateSourceAndNoOthers() {
    #expect(Set(QuotaProviderCatalog.supported) == [.claude, .codex, .copilot, .cursor])
    #expect(Set(QuotaProviderCatalog.unsupported) == [.gemini])
  }

  @Test func sourcesSayWhetherTheyAreDocumentedAPIsOrLocalLogs() {
    // The distinction lives in the source text now: it used to be a `kind` payload nothing read.
    guard case .supported(let claude, _) = QuotaProviderCatalog.support(for: .claude),
      case .supported(let copilot, _) = QuotaProviderCatalog.support(for: .copilot),
      case .supported(let codex, _) = QuotaProviderCatalog.support(for: .codex),
      case .supported(let cursor, _) = QuotaProviderCatalog.support(for: .cursor)
    else {
      Issue.record("a shipped provider is not supported")
      return
    }
    #expect(claude.contains("API"))
    #expect(copilot.contains("API"))
    #expect(codex.contains("logs"))
    #expect(cursor.contains("read-only"))
  }

  @Test func unsupportedReasonsNameWhatWasRuledOut() {
    guard case .unsupported(let gemini) = QuotaProviderCatalog.support(for: .gemini) else {
      Issue.record("expected gemini to be unsupported")
      return
    }
    #expect(gemini.contains("OAuth"))
  }

  @Test func onlyProvidersWithAnAPIKeyHaveKeychainItemsAndTheyAreThePluginsOwn() {
    let items = QuotaProviderID.allCases.compactMap { AIQuotaModel.keychainItem(for: $0) }
    #expect(items.count == 2)
    #expect(Set(items.map(\.service)).count == 2)
    #expect(items.allSatisfy { $0.service.hasPrefix("dev.notchrig.aiquota.") })
    #expect(AIQuotaModel.keychainItem(for: .codex) == nil)
    #expect(AIQuotaModel.keychainItem(for: .cursor) == nil)
    #expect(AIQuotaModel.keychainItem(for: .gemini) == nil)
  }
}

struct AIQuotaActivityPlannerTests {
  private func warning(_ provider: QuotaProviderID, _ percent: Int)
    -> AIQuotaActivityPlanner.Warning
  {
    .init(
      provider: provider,
      window: QuotaWindow(
        id: "w", label: "w", usedFraction: Double(percent) / 100, resetsAt: nil))
  }

  @Test func nothingToShowMeansNoActivity() {
    #expect(AIQuotaActivityPlanner.activity(for: []) == nil)
  }

  @Test func aSingleWarningNamesTheProviderAndPercentage() throws {
    let activity = try #require(AIQuotaActivityPlanner.activity(for: [warning(.copilot, 85)]))
    #expect(activity.key == "warning")
    #expect(activity.content == .text("Copilot 85%"))
    #expect(activity.priority == .timeSensitive)
  }

  @Test func severalWarningsStayOneActivityNamingTheFullest() throws {
    let activity = try #require(
      AIQuotaActivityPlanner.activity(for: [
        warning(.claude, 82), warning(.codex, 97), warning(.copilot, 90),
      ]))
    #expect(activity.content == .text("Codex 97% +2"))
  }
}
