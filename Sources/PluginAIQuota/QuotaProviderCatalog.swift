import Foundation

/// Why a provider is, or is not, supported.
///
/// The rules for a source: an official, documented usage API called with a key the user supplies,
/// or local CLI logs the user points at, read-only, never reading credentials. Web sessions and
/// cookies, other apps' Keychain items and tokens, and private endpoints are not sources.
enum ProviderSupport: Hashable, Sendable {
  /// `source` names where the numbers come from, including whether that is an official API or a
  /// folder of local CLI logs. It used to carry that distinction in a separate `kind` that nothing
  /// read.
  case supported(source: String, caveat: String)
  case unsupported(reason: String)

  var isSupported: Bool {
    if case .supported = self { return true }
    return false
  }
}

enum QuotaProviderCatalog {
  static func support(for provider: QuotaProviderID) -> ProviderSupport {
    switch provider {
    case .claude:
      .supported(
        source: L10n.string("Anthropic Admin API cost report (api.anthropic.com)"),
        caveat: L10n.string(
          "Needs an Admin API key of an Anthropic Console organization and shows spend against a monthly budget you set. Claude subscription limits (Pro and Max) have no official API."
        ))
    case .copilot:
      .supported(
        source: L10n.string(
          "GitHub billing REST API, usage of a personal Copilot plan (api.github.com)"),
        caveat: L10n.string(
          "Needs a GitHub token that may read your billing plan. The report does not include your allowance, so you enter it."
        ))
    case .codex:
      .supported(
        source: L10n.string("Codex session logs in a folder you choose, read-only"),
        caveat: L10n.string(
          "Shows the rate limits the Codex CLI recorded in its last session. Usage from other devices or the web app does not appear until the CLI runs here."
        ))
    case .cursor:
      .supported(
        source: L10n.string(
          "Local Cursor / Grok Build SDK run stores (runs table, read-only), with optional cached enterprise usage snapshot from state.vscdb"
        ),
        caveat: L10n.string(
          "Local token counts cover @cursor/sdk sessions (such as T3 Code), not Grok Build Desktop GUI turns, and carry no dollar limit unless you set a monthly token budget. The opt-in enterprise snapshot reads only aiSettings.enterprisePlanUsageSnapshot (never auth keys) and may be stale until the app refreshes it."
        ))
    case .gemini:
      .unsupported(
        reason: L10n.string(
          "Google offers no API that reports the quota of a Gemini API key or a Gemini CLI login. Cloud Monitoring needs OAuth, not a key, and the CLI keeps no usage numbers in its local files."
        ))
    }
  }

  static var supported: [QuotaProviderID] {
    QuotaProviderID.allCases.filter { support(for: $0).isSupported }
  }

  static var unsupported: [QuotaProviderID] {
    QuotaProviderID.allCases.filter { !support(for: $0).isSupported }
  }
}
