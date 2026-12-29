import Foundation
import NotchPluginSDK
import Observation

/// Holds live evaluation, unit/currency converter state, bounded in-memory history, and manual-only
/// currency refresh for `PluginQuickCalc`.
@Observable
@MainActor
final class QuickCalcModel {
  enum CommandKey {
    static let openCalculator = "open-calculator"
    static let copyResult = "copy-result"
    static let clearHistory = "clear-history"
    static let refreshRates = "refresh-rates"
  }

  static let maximumHistoryEntries = 20

  let settings: QuickCalcSettings
  private(set) var history: [QuickCalcResult] = []
  private(set) var lastResult: QuickCalcResult?
  private(set) var statusMessage: String?
  private(set) var isRefreshingRates = false

  @ObservationIgnored private let context: PluginContext
  @ObservationIgnored private let services: QuickCalcServices
  @ObservationIgnored private var refreshTask: Task<Void, Never>?
  @ObservationIgnored private var generation: UInt64 = 0
  @ObservationIgnored private var isStopped = false

  init(context: PluginContext, services: QuickCalcServices) {
    self.context = context
    self.services = services
    self.settings = QuickCalcSettings(context: context)

    settings.onChange = { [weak self] _, _ in
      guard let self, !self.isStopped else { return }
      self.publishCommands()
    }
    publishCommands()
  }

  var activeRates: CurrencyRates {
    settings.activeRates
  }

  /// Evaluates input purely offline.
  func evaluate(_ input: String) -> Result<QuickCalcResult, QuickCalcEngine.EngineError> {
    QuickCalcEngine.evaluate(input, currencyRates: activeRates)
  }

  /// Evaluates `input`, updates `lastResult`, appends to bounded in-memory history, and optionally
  /// copies the result to the clipboard.
  @discardableResult
  func submit(_ input: String, copyToPasteboard: Bool = true) -> Result<
    QuickCalcResult, QuickCalcEngine.EngineError
  > {
    guard !isStopped else { return .failure(.message(L10n.string("Plugin is stopped."))) }
    let outcome = evaluate(input)
    if case .success(let result) = outcome {
      record(result, copyToPasteboard: copyToPasteboard)
    } else if case .failure(let error) = outcome {
      statusMessage = error.userMessage
    }
    return outcome
  }

  func presentQuickInput() {
    guard !isStopped else { return }
    services.presenter.present(
      hideFromScreenCapture: settings.values.hideInputFromScreenCapture,
      evaluate: { [weak self] text in
        guard let self else { return .failure(.message(L10n.string("Plugin is stopped."))) }
        return self.evaluate(text)
      },
      commit: { [weak self] result in
        self?.record(result, copyToPasteboard: true)
      }
    )
  }

  func copyText(_ text: String) {
    guard !isStopped, !text.isEmpty else { return }
    services.pasteboard.copy(text)
    statusMessage = L10n.format("Copied %@.", text)
  }

  func copyLastResult() {
    guard !isStopped, let lastResult else { return }
    copyText(lastResult.copyText)
  }

  func clearHistory() {
    guard !isStopped else { return }
    history = []
    lastResult = nil
    statusMessage = L10n.string("History cleared.")
    publishCommands()
  }

  /// Validates and saves a user-edited exchange rate relative to 1 EUR. Rejects invalid inputs
  /// without modifying existing valid rates.
  @discardableResult
  func updateCustomRate(_ rawValue: String, for code: CurrencyCode) -> String? {
    guard !isStopped else { return L10n.string("Plugin is stopped.") }
    guard code != .eur else { return nil }
    let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let value = Double(trimmed) else {
      return CurrencyError.invalidRate(code).userMessage
    }
    var next = activeRates
    let dateLabel = Self.isoDateString(from: services.now())
    do {
      try next.setRate(value, for: code, dateLabel: dateLabel)
    } catch {
      return error.userMessage
    }
    settings.values.customRates = next
    statusMessage = L10n.format("Updated %@ rate.", code.rawValue)
    return nil
  }

  func resetRatesToBundled() {
    guard !isStopped else { return }
    settings.values.customRates = nil
    statusMessage = L10n.string("Reset to bundled static reference rates.")
  }

  /// Manually fetches latest EUR-based rates from `api.frankfurter.dev`.
  /// Strictly gated by `settings.values.allowManualCurrencyRefresh` inside the model itself so
  /// neither UI nor Command Palette can trigger network traffic while disabled.
  func refreshCurrencyRates() {
    guard !isStopped else { return }
    guard settings.values.allowManualCurrencyRefresh else {
      statusMessage = CurrencyError.refreshDisabled.userMessage
      return
    }
    guard !isRefreshingRates else { return }

    generation &+= 1
    let runGeneration = generation
    isRefreshingRates = true
    statusMessage = L10n.string("Refreshing rates from api.frankfurter.dev…")

    let session = FrankfurterRateSession(client: services.httpClient)
    refreshTask = context.run { [weak self] in
      do {
        let fetched = try await session.fetchLatestRates()
        guard let self, !self.isStopped, self.generation == runGeneration else { return }
        self.isRefreshingRates = false
        self.refreshTask = nil
        self.settings.values.customRates = fetched
        self.statusMessage = L10n.format("Rates updated (%@).", fetched.dateLabel)
      } catch is CancellationError {
        guard let self, !self.isStopped, self.generation == runGeneration else { return }
        self.isRefreshingRates = false
        self.refreshTask = nil
      } catch let error as CurrencyError {
        guard let self, !self.isStopped, self.generation == runGeneration else { return }
        self.isRefreshingRates = false
        self.refreshTask = nil
        self.statusMessage = error.userMessage
      } catch {
        guard let self, !self.isStopped, self.generation == runGeneration else { return }
        self.isRefreshingRates = false
        self.refreshTask = nil
        self.statusMessage = CurrencyError.network.userMessage
      }
    }
  }

  func stop() {
    guard !isStopped else { return }
    isStopped = true
    generation &+= 1
    settings.onChange = nil
    services.presenter.dismiss()
    refreshTask?.cancel()
    refreshTask = nil
    services.httpClient.cancelAll()
    isRefreshingRates = false
    history = []
    lastResult = nil
    statusMessage = nil
    context.setCommands([])
  }

  // MARK: Private

  private func record(_ result: QuickCalcResult, copyToPasteboard: Bool) {
    guard !isStopped else { return }
    lastResult = result
    history.removeAll { $0.expression == result.expression && $0.value == result.value }
    history.insert(result, at: 0)
    if history.count > Self.maximumHistoryEntries {
      history = Array(history.prefix(Self.maximumHistoryEntries))
    }
    if copyToPasteboard {
      services.pasteboard.copy(result.copyText)
      statusMessage = L10n.format("Copied %@.", result.copyText)
    } else {
      statusMessage = nil
    }
    publishCommands()
  }

  private func publishCommands() {
    var commands: [PluginCommand] = [
      PluginCommand(
        key: CommandKey.openCalculator,
        title: L10n.string("Quick Calc…"),
        keywords: ["math", "calculator", "unit", "currency", "convert"],
        systemImage: "function"
      ) { [weak self] in
        self?.presentQuickInput()
      }
    ]

    if let lastResult {
      commands.append(
        PluginCommand(
          key: CommandKey.copyResult,
          title: L10n.format("Copy Last Result (%@)", lastResult.copyText),
          systemImage: "doc.on.doc"
        ) { [weak self] in
          self?.copyLastResult()
        }
      )
    }

    if !history.isEmpty {
      commands.append(
        PluginCommand(
          key: CommandKey.clearHistory,
          title: L10n.string("Clear Calc History"),
          systemImage: "trash"
        ) { [weak self] in
          self?.clearHistory()
        }
      )
    }

    if settings.values.allowManualCurrencyRefresh {
      commands.append(
        PluginCommand(
          key: CommandKey.refreshRates,
          title: L10n.string("Refresh Currency Rates"),
          keywords: ["currency", "exchange", "rates", "frankfurter"],
          systemImage: "arrow.clockwise"
        ) { [weak self] in
          self?.refreshCurrencyRates()
        }
      )
    }

    context.setCommands(commands)
  }

  private static func isoDateString(from date: Date) -> String {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withFullDate]
    formatter.timeZone = TimeZone(identifier: "UTC")
    return formatter.string(from: date)
  }
}
