import Foundation

/// The AI tools the plugin knows about. Not every one of them has a legitimate data source: see
/// `QuotaProviderCatalog`.
enum QuotaProviderID: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
  case claude
  case cursor
  case codex
  case gemini
  case copilot

  var id: Self { self }

  var title: String {
    switch self {
    case .claude: "Claude"
    case .cursor: "Cursor / Grok Build"
    case .codex: "Codex"
    case .gemini: "Gemini"
    case .copilot: "GitHub Copilot"
    }
  }

  /// Short name for the notch, where space is tight.
  var shortTitle: String {
    switch self {
    case .copilot: "Copilot"
    case .cursor: "Cursor"
    default: title
    }
  }
}

/// One limit of one provider, for example "premium requests this month" or "5-hour window".
struct QuotaWindow: Hashable, Sendable, Identifiable {
  /// Stable within a provider, for example `month` or `primary`.
  let id: String
  let label: String
  /// Used share of the limit. 1 means the limit is reached; usage can exceed it.
  let usedFraction: Double
  /// When the window starts over. Alerts are raised once per window, so this identifies it.
  let resetsAt: Date?
  let detail: String?

  /// Usage above this is shown as the same "far over the limit".
  static let maximumFraction = 9.99

  init(id: String, label: String, usedFraction: Double, resetsAt: Date?, detail: String? = nil) {
    self.id = id
    self.label = label
    // A malformed number from a server must not poison the comparison with the threshold.
    self.usedFraction =
      usedFraction.isFinite ? min(max(usedFraction, 0), Self.maximumFraction) : 0
    self.resetsAt = resetsAt
    self.detail = detail
  }

  var percent: Int { Int((usedFraction * 100).rounded()) }

  func renamed(id: String) -> QuotaWindow {
    QuotaWindow(
      id: id, label: label, usedFraction: usedFraction, resetsAt: resetsAt, detail: detail)
  }
}

/// Everything one successful poll learned about one provider.
struct QuotaReading: Hashable, Sendable {
  /// Empty when the source has nothing current, for example a Codex log without a running window.
  var windows: [QuotaWindow]
  var fetchedAt: Date
  /// When the numbers were true. Later than `fetchedAt` is impossible; earlier happens with local
  /// logs, which only change when the tool runs.
  var observedAt: Date

  init(windows: [QuotaWindow], fetchedAt: Date, observedAt: Date? = nil) {
    self.windows = windows
    self.fetchedAt = fetchedAt
    self.observedAt = min(observedAt ?? fetchedAt, fetchedAt)
  }
}

/// A source of usage numbers. Each provider is an independent conformance: a failing one must not
/// affect the others.
protocol QuotaProvider: Sendable {
  var id: QuotaProviderID { get }
  /// The provider never polls faster than this, whatever the user asked for.
  var minimumInterval: TimeInterval { get }
  /// Throws `QuotaError`, or `CancellationError` when the surrounding task is cancelled.
  func fetch(now: Date) async throws -> QuotaReading
}

/// The clock polling runs on, replaceable in tests.
struct QuotaClock: Sendable {
  var now: @MainActor @Sendable () -> Date
  /// Throws `CancellationError` when the surrounding task is cancelled.
  var sleep: @MainActor @Sendable (TimeInterval) async throws -> Void

  static let system = Self(
    now: { Date() },
    sleep: { try await Task.sleep(for: .seconds($0), clock: .continuous) }
  )
}
