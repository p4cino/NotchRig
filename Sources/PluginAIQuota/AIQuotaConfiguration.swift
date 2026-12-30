import Foundation

/// Reads one key of a persisted value, falling back when it is missing or damaged.
private func read<Value: Decodable, Key: CodingKey>(
  _ container: KeyedDecodingContainer<Key>, _ key: Key, or fallback: Value
) -> Value {
  (try? container.decodeIfPresent(Value.self, forKey: key)) ?? fallback
}

/// Claude through the Anthropic Admin API: spend this month against a budget the user sets.
struct ClaudeSettings: Hashable, Codable, Sendable {
  static let budgetRange = 0.0...1_000_000.0

  var isEnabled = false
  /// Set when the user saves an admin key. Until then nothing touches the Keychain.
  var hasCredential = false
  /// The Admin API reports spend, not a limit, so the user says what counts as "full".
  var monthlyBudgetUSD = 0.0 {
    didSet { monthlyBudgetUSD = Self.clamped(monthlyBudgetUSD) }
  }

  init() {}

  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let defaults = Self()
    isEnabled = read(container, .isEnabled, or: defaults.isEnabled)
    hasCredential = read(container, .hasCredential, or: defaults.hasCredential)
    monthlyBudgetUSD = Self.clamped(read(container, .monthlyBudgetUSD, or: 0.0))
  }

  private static func clamped(_ value: Double) -> Double {
    value.isFinite ? min(max(value, budgetRange.lowerBound), budgetRange.upperBound) : 0
  }
}

/// GitHub Copilot through the GitHub billing REST API.
struct CopilotSettings: Hashable, Codable, Sendable {
  /// The two usage reports GitHub documents for a personal plan.
  enum Billing: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    /// Monthly plans since GitHub moved to usage-based billing. Measured in USD of AI credits.
    case aiCredits
    /// Annual plans that kept request-based billing. Measured in premium requests.
    case premiumRequests

    var id: Self { self }

    var title: String {
      switch self {
      case .aiCredits: L10n.string("AI credits (monthly plan)")
      case .premiumRequests: L10n.string("Premium requests (annual plan)")
      }
    }
  }

  static let allowanceRange = 0.0...1_000_000.0

  var isEnabled = false
  var hasCredential = false
  /// Not secret. It is a path segment of the request, so it is validated.
  var username = ""
  var billing = Billing.aiCredits
  /// What the plan includes each month: USD of credits, or a number of premium requests. The
  /// reports carry usage but not the allowance, so the user enters it.
  var monthlyAllowance = 0.0 {
    didSet { monthlyAllowance = Self.clamped(monthlyAllowance) }
  }

  init() {}

  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let defaults = Self()
    isEnabled = read(container, .isEnabled, or: defaults.isEnabled)
    hasCredential = read(container, .hasCredential, or: defaults.hasCredential)
    username = read(container, .username, or: defaults.username)
    billing = read(container, .billing, or: defaults.billing)
    monthlyAllowance = Self.clamped(read(container, .monthlyAllowance, or: 0.0))
  }

  /// A GitHub login: letters, digits and single hyphens, at most 39 characters. Checked because
  /// the name becomes part of the request path.
  static func isValidUsername(_ text: String) -> Bool {
    guard (1...39).contains(text.utf8.count), text.first != "-", text.last != "-" else {
      return false
    }
    return text.utf8.allSatisfy {
      (0x30...0x39).contains($0) || (0x41...0x5A).contains($0) || (0x61...0x7A).contains($0)
        || $0 == 0x2D
    }
  }

  private static func clamped(_ value: Double) -> Double {
    value.isFinite ? min(max(value, allowanceRange.lowerBound), allowanceRange.upperBound) : 0
  }
}

/// Codex through the session logs the CLI keeps on this Mac.
struct CodexSettings: Hashable, Codable, Sendable {
  var isEnabled = false
  /// The folder the user pointed at, usually `~/.codex/sessions`. Empty until they do.
  var logDirectory = ""

  init() {}

  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let defaults = Self()
    isEnabled = read(container, .isEnabled, or: defaults.isEnabled)
    logDirectory = read(container, .logDirectory, or: defaults.logDirectory)
  }
}

/// Cursor / Grok Build through local `@cursor/sdk` run stores, with an optional opt-in fallback to
/// the cached enterprise plan snapshot in `state.vscdb`.
struct CursorSettings: Hashable, Codable, Sendable {
  static let tokenBudgetRange = 0.0...1_000_000_000_000.0
  static let snapshotMaxAgeRange = 1...168
  static let defaultSnapshotMaxAgeHours = 24

  var isEnabled = false
  /// Usually `~/.cursor/projects`. Empty until the user chooses it.
  var projectsDirectory = ""
  /// Local run stores carry token counts but no limit, so the user sets what counts as "full".
  var monthlyTokenBudget = 0.0 {
    didSet { monthlyTokenBudget = Self.clampedBudget(monthlyTokenBudget) }
  }
  /// Opt-in fallback reading only `aiSettings.enterprisePlanUsageSnapshot` from `state.vscdb`.
  var useEnterpriseSnapshotFallback = false
  /// Empty auto-detects the default Cursor / Grok Build `state.vscdb` path.
  var stateDatabasePath = ""
  /// Snapshots older than this fall behind local SDK token counts when both are available.
  var snapshotMaxAgeHours = Self.defaultSnapshotMaxAgeHours {
    didSet { snapshotMaxAgeHours = Self.clampedMaxAge(snapshotMaxAgeHours) }
  }

  init() {}

  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let defaults = Self()
    isEnabled = read(container, .isEnabled, or: defaults.isEnabled)
    projectsDirectory = read(container, .projectsDirectory, or: defaults.projectsDirectory)
    monthlyTokenBudget = Self.clampedBudget(read(container, .monthlyTokenBudget, or: 0.0))
    useEnterpriseSnapshotFallback = read(
      container, .useEnterpriseSnapshotFallback, or: defaults.useEnterpriseSnapshotFallback)
    stateDatabasePath = read(container, .stateDatabasePath, or: defaults.stateDatabasePath)
    snapshotMaxAgeHours = Self.clampedMaxAge(
      read(container, .snapshotMaxAgeHours, or: defaults.snapshotMaxAgeHours))
  }

  private static func clampedBudget(_ value: Double) -> Double {
    value.isFinite ? min(max(value, tokenBudgetRange.lowerBound), tokenBudgetRange.upperBound) : 0
  }

  private static func clampedMaxAge(_ value: Int) -> Int {
    min(max(value, snapshotMaxAgeRange.lowerBound), snapshotMaxAgeRange.upperBound)
  }
}

/// Whether a provider can poll right now.
enum QuotaReadiness: Hashable, Sendable {
  case disabled
  /// Enabled, but the user still has to fill something in. `String` says what.
  case needsSetup(String)
  case ready
  /// No legitimate source exists; see `QuotaProviderCatalog`.
  case unsupported
}

/// Non-secret settings. Keys live only in the Keychain.
struct AIQuotaConfiguration: Hashable, Codable, Sendable {
  /// Seconds between polls. Never lower than five minutes: these are billing and log reports that
  /// change slowly, and some services ask for far less traffic.
  static let intervalRange = 300...3600
  static let defaultInterval = 300
  static let thresholdRange = 50...99
  static let defaultThreshold = 80

  var refreshInterval = Self.defaultInterval {
    didSet { refreshInterval = Self.clamped(refreshInterval, to: Self.intervalRange) }
  }
  /// Usage in percent at which a warning is raised.
  var warningThreshold = Self.defaultThreshold {
    didSet { warningThreshold = Self.clamped(warningThreshold, to: Self.thresholdRange) }
  }
  var claude = ClaudeSettings()
  var copilot = CopilotSettings()
  var codex = CodexSettings()
  var cursor = CursorSettings()
  /// Token and cost statistics from local logs. Independent of the limits above.
  var usage = AIUsageSettings()

  init() {}

  /// Tolerates missing, unknown and out-of-range values from persisted preferences.
  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let defaults = Self()
    refreshInterval = Self.clamped(
      read(container, .refreshInterval, or: defaults.refreshInterval), to: Self.intervalRange)
    warningThreshold = Self.clamped(
      read(container, .warningThreshold, or: defaults.warningThreshold), to: Self.thresholdRange)
    claude = read(container, .claude, or: defaults.claude)
    copilot = read(container, .copilot, or: defaults.copilot)
    codex = read(container, .codex, or: defaults.codex)
    cursor = read(container, .cursor, or: defaults.cursor)
    usage = read(container, .usage, or: defaults.usage)
  }

  var interval: TimeInterval { TimeInterval(refreshInterval) }

  func readiness(of provider: QuotaProviderID) -> QuotaReadiness {
    switch provider {
    case .claude:
      guard claude.isEnabled else { return .disabled }
      if !claude.hasCredential { return .needsSetup(L10n.string("an Admin API key")) }
      if claude.monthlyBudgetUSD <= 0 { return .needsSetup(L10n.string("a monthly budget")) }
      return .ready
    case .copilot:
      guard copilot.isEnabled else { return .disabled }
      if !CopilotSettings.isValidUsername(copilot.username) {
        return .needsSetup(L10n.string("your GitHub username"))
      }
      if !copilot.hasCredential { return .needsSetup(L10n.string("a GitHub token")) }
      if copilot.monthlyAllowance <= 0 { return .needsSetup(L10n.string("the monthly allowance")) }
      return .ready
    case .codex:
      guard codex.isEnabled else { return .disabled }
      if !Self.isUsableDirectory(codex.logDirectory) {
        return .needsSetup(L10n.string("the Codex log folder"))
      }
      return .ready
    case .cursor:
      guard cursor.isEnabled else { return .disabled }
      let hasProjects = Self.isUsableDirectory(cursor.projectsDirectory)
      let hasSnapshot =
        cursor.useEnterpriseSnapshotFallback
        && (cursor.stateDatabasePath.isEmpty
          || Self.isUsableFile(cursor.stateDatabasePath, expectedExtension: "vscdb"))
      guard hasProjects || hasSnapshot else {
        return .needsSetup(
          cursor.useEnterpriseSnapshotFallback
            ? L10n.string("the Cursor projects folder or a valid state.vscdb")
            : L10n.string("the Cursor projects folder"))
      }
      return .ready
    case .gemini:
      return .unsupported
    }
  }

  var readyProviders: [QuotaProviderID] {
    QuotaProviderID.allCases.filter { readiness(of: $0) == .ready }
  }

  /// An absolute path without `..`. Whether it is a folder is checked when it is read.
  static func isUsableDirectory(_ path: String) -> Bool {
    guard path.hasPrefix("/"), path.utf8.count <= 1024, !path.contains("\0") else { return false }
    let parts = path.split(separator: "/", omittingEmptySubsequences: true)
    return !parts.isEmpty && !parts.contains("..")
  }

  /// An absolute file path without `..` or trailing slash, optionally matching an extension.
  static func isUsableFile(_ path: String, expectedExtension: String? = nil) -> Bool {
    guard isUsableDirectory(path), !path.hasSuffix("/") else { return false }
    if let expectedExtension {
      let ext = URL(fileURLWithPath: path).pathExtension
      return ext.caseInsensitiveCompare(expectedExtension) == .orderedSame
    }
    return true
  }

  private static func clamped(_ value: Int, to range: ClosedRange<Int>) -> Int {
    min(max(value, range.lowerBound), range.upperBound)
  }
}
