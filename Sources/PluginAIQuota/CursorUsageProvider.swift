import Foundation

/// One row read from the `runs` table of a `@cursor/sdk` `index.db` store.
///
/// Nothing from the `agents` table is ever read, because `agents.metadata_json` stores blob
/// encryption keys.
struct CursorSDKRunRecord: Hashable, Sendable {
  var runID: String
  var model: String?
  var createdAt: Date
  var finishedAt: Date?
  var usageJSON: String
}

/// Aggregated local `@cursor/sdk` token counts for one billing month.
struct CursorSDKUsageTotals: Hashable, Sendable {
  var runCount: Int
  var inputTokens: Double
  var outputTokens: Double
  var cacheReadTokens: Double
  var cacheWriteTokens: Double
  var reasoningTokens: Double
  var totalTokens: Double
  var latestAt: Date
}

/// Aggregated cached enterprise usage snapshot parsed from `state.vscdb`.
///
/// Identity fields (`authId`, `teamId`, `userId`) are ignored during parsing and never stored.
struct CursorSnapshotSummary: Hashable, Sendable {
  var periodStart: Date
  var periodEnd: Date
  var fetchedAt: Date
  var spendCents: Double
  var effectiveLimitCents: Double
  var totalTokens: Double
}

/// Reads local `@cursor/sdk` run stores. The real implementation lives in `macOS/`.
protocol CursorSDKUsageSource: Sendable {
  func runs(in directory: String, since: Date) async throws -> [CursorSDKRunRecord]
}

/// Reads the single cached enterprise snapshot key from `state.vscdb`. The real implementation
/// lives in `macOS/`.
protocol CursorUsageSnapshotSource: Sendable {
  func snapshotJSON(at path: String) async throws -> Data
}

/// Bounds for what local Cursor / Grok Build readers may touch.
enum CursorLimits {
  static let snapshotKey = "aiSettings.enterprisePlanUsageSnapshot"
  static let maximumSnapshotBytes = 1_048_576
  static let maximumUsageJSONBytes = 64 * 1024
  static let maximumDatabases = 500
  static let maximumRuns = 50_000
  static let busyTimeoutMilliseconds: Int32 = 1_000
}

/// Default locations probed when the user leaves the optional `state.vscdb` override empty.
enum CursorPaths {
  static func stateDatabaseCandidates(homeDirectory: String) -> [String] {
    let trimmed =
      homeDirectory.hasSuffix("/") ? String(homeDirectory.dropLast()) : homeDirectory
    guard !trimmed.isEmpty else { return [] }
    return [
      "\(trimmed)/Library/Application Support/Cursor/User/globalStorage/state.vscdb",
      "\(trimmed)/Library/Application Support/Grok Build/User/globalStorage/state.vscdb",
      "\(trimmed)/Library/Application Support/GrokBuild/User/globalStorage/state.vscdb",
    ]
  }

  /// Replaces the user's home prefix with `~` for compact display in Settings.
  static func displayPath(_ path: String, homeDirectory: String) -> String {
    let trimmed =
      homeDirectory.hasSuffix("/") ? String(homeDirectory.dropLast()) : homeDirectory
    guard !trimmed.isEmpty, path.hasPrefix(trimmed + "/") else { return path }
    return "~" + path.dropFirst(trimmed.count)
  }
}

/// Compact token formatter for captions, safe for arbitrary server or log numbers.
enum CursorTokenFormatter {
  static func format(_ value: Double) -> String {
    guard value.isFinite, value >= 0 else { return "?" }
    if value >= 1_000_000_000 {
      return formatted(value / 1_000_000_000, decimals: 2, suffix: "B")
    }
    if value >= 1_000_000 {
      return formatted(value / 1_000_000, decimals: 1, suffix: "M")
    }
    if value >= 1_000 {
      return formatted(value / 1_000, decimals: 1, suffix: "K")
    }
    return quotaNumber(value)
  }

  private static func formatted(_ scaled: Double, decimals: Int, suffix: String) -> String {
    let factor = pow(10.0, Double(decimals))
    let rounded = (scaled * factor).rounded() / factor
    if rounded == rounded.rounded() {
      return String(format: "%.0f%@", rounded, suffix)
    }
    let text = String(format: "%.*f", decimals, rounded)
    var trimmed = text
    while trimmed.hasSuffix("0") { trimmed.removeLast() }
    if trimmed.hasSuffix(".") { trimmed.removeLast() }
    return trimmed + suffix
  }
}

/// Parses ISO-8601 timestamps with or without fractional seconds.
enum CursorDateParser {
  static func parseISO8601(_ value: String?) -> Date? {
    guard let value, !value.isEmpty else { return nil }
    let fractional = ISO8601DateFormatter()
    fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let date = fractional.date(from: value) { return date }
    let plain = ISO8601DateFormatter()
    plain.formatOptions = [.withInternetDateTime]
    return plain.date(from: value)
  }
}

private func cursorNonNegativeNumber(_ value: Any?) -> Double? {
  let parsed: Double?
  if let number = quotaDouble(value) {
    parsed = number
  } else if let text = value as? String {
    parsed = Double(text.trimmingCharacters(in: .whitespaces))
  } else {
    parsed = nil
  }
  guard let parsed, parsed.isFinite else { return nil }
  return max(parsed, 0)
}

/// Aggregates local `@cursor/sdk` `runs.usage_json` rows for one UTC month.
enum CursorSDKUsageParser {
  private struct ParsedRun {
    var input: Double
    var output: Double
    var cacheRead: Double
    var cacheWrite: Double
    var reasoning: Double
    var total: Double
    var at: Date
  }

  static func summarize(_ records: [CursorSDKRunRecord], in month: BillingMonth)
    -> CursorSDKUsageTotals?
  {
    var byRunID: [String: ParsedRun] = [:]
    for record in records {
      guard !record.runID.isEmpty,
        record.createdAt >= month.start, record.createdAt < month.end,
        let parsed = parseRun(record)
      else { continue }
      if let existing = byRunID[record.runID] {
        if parsed.at > existing.at || (parsed.at == existing.at && parsed.total > existing.total) {
          byRunID[record.runID] = parsed
        }
      } else {
        byRunID[record.runID] = parsed
      }
    }
    guard !byRunID.isEmpty else { return nil }

    var input = 0.0
    var output = 0.0
    var cacheRead = 0.0
    var cacheWrite = 0.0
    var reasoning = 0.0
    var total = 0.0
    var latestAt = Date.distantPast

    for run in byRunID.values {
      input += run.input
      output += run.output
      cacheRead += run.cacheRead
      cacheWrite += run.cacheWrite
      reasoning += run.reasoning
      total += run.total
      if run.at > latestAt { latestAt = run.at }
    }
    guard total.isFinite, input.isFinite, output.isFinite, cacheRead.isFinite,
      cacheWrite.isFinite, reasoning.isFinite
    else { return nil }

    return CursorSDKUsageTotals(
      runCount: byRunID.count,
      inputTokens: input,
      outputTokens: output,
      cacheReadTokens: cacheRead,
      cacheWriteTokens: cacheWrite,
      reasoningTokens: reasoning,
      totalTokens: total,
      latestAt: latestAt)
  }

  private static func parseRun(_ record: CursorSDKRunRecord) -> ParsedRun? {
    let utf8Count = record.usageJSON.utf8.count
    guard utf8Count > 0, utf8Count <= CursorLimits.maximumUsageJSONBytes,
      let object = try? JSONSerialization.jsonObject(with: Data(record.usageJSON.utf8))
        as? [String: Any]
    else { return nil }

    let input = cursorNonNegativeNumber(object["inputTokens"]) ?? 0
    let output = cursorNonNegativeNumber(object["outputTokens"]) ?? 0
    let cacheRead = cursorNonNegativeNumber(object["cacheReadTokens"]) ?? 0
    let cacheWrite = cursorNonNegativeNumber(object["cacheWriteTokens"]) ?? 0
    let reasoning = cursorNonNegativeNumber(object["reasoningTokens"]) ?? 0
    let explicitTotal = cursorNonNegativeNumber(object["totalTokens"])
    let total = explicitTotal ?? (input + output)
    guard total.isFinite else { return nil }

    let at = max(record.finishedAt ?? record.createdAt, record.createdAt)
    return ParsedRun(
      input: input, output: output, cacheRead: cacheRead, cacheWrite: cacheWrite,
      reasoning: reasoning, total: total, at: at)
  }
}

/// Parses `aiSettings.enterprisePlanUsageSnapshot` while discarding identity fields.
enum CursorSnapshotParser {
  static func parse(_ data: Data, containing now: Date) -> CursorSnapshotSummary? {
    guard !data.isEmpty, data.count <= CursorLimits.maximumSnapshotBytes,
      let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let charts = root["charts"] as? [[String: Any]]
    else { return nil }

    let fallbackFetchedAt = dateFromMilliseconds(root["fetchedAt"])
    var best: CursorSnapshotSummary?

    for chart in charts {
      guard let periodStart = dateFromMilliseconds(chart["periodStartMs"]),
        let periodEnd = dateFromMilliseconds(chart["periodEndMs"]),
        periodStart <= now, now < periodEnd,
        let fetchedAt = dateFromMilliseconds(chart["fetchedAt"]) ?? fallbackFetchedAt,
        let response = decodeResponse(chart["response"]),
        let limitCents = cursorNonNegativeNumber(response["effectiveLimitCents"]),
        limitCents > 0
      else { continue }

      var spendCents = 0.0
      var totalTokens = 0.0
      if let dailySpend = response["dailySpend"] as? [[String: Any]] {
        for entry in dailySpend {
          spendCents += cursorNonNegativeNumber(entry["spendCents"]) ?? 0
          totalTokens += cursorNonNegativeNumber(entry["totalTokens"]) ?? 0
        }
      }
      guard spendCents.isFinite, totalTokens.isFinite else { continue }

      let candidate = CursorSnapshotSummary(
        periodStart: periodStart,
        periodEnd: periodEnd,
        fetchedAt: fetchedAt,
        spendCents: spendCents,
        effectiveLimitCents: limitCents,
        totalTokens: totalTokens)
      if best == nil || candidate.fetchedAt > best!.fetchedAt {
        best = candidate
      }
    }
    return best
  }

  private static func decodeResponse(_ value: Any?) -> [String: Any]? {
    if let dict = value as? [String: Any] { return dict }
    guard let text = value as? String,
      !text.isEmpty,
      text.utf8.count <= CursorLimits.maximumSnapshotBytes
    else { return nil }
    return try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
  }

  private static func dateFromMilliseconds(_ value: Any?) -> Date? {
    guard let ms = cursorNonNegativeNumber(value), ms > 0 else { return nil }
    return Date(timeIntervalSince1970: ms / 1000)
  }
}

/// Cursor / Grok Build usage provider combining:
/// 1. fresh cached enterprise snapshot (`state.vscdb`, opt-in),
/// 2. local `@cursor/sdk` token counts (`sdk-agent-store/*/index.db`),
/// 3. stale cached enterprise snapshot as a final fallback.
struct CursorUsageProvider: QuotaProvider {
  static let spendWindowID = "month-spend"
  static let tokensWindowID = "month-tokens"

  let id = QuotaProviderID.cursor
  let minimumInterval: TimeInterval = 300
  let sdkSource: (any CursorSDKUsageSource)?
  let snapshotSource: (any CursorUsageSnapshotSource)?
  let settings: CursorSettings

  func fetch(now: Date) async throws -> QuotaReading {
    let hasProjects =
      AIQuotaConfiguration.isUsableDirectory(settings.projectsDirectory) && sdkSource != nil
    let hasSnapshot =
      settings.useEnterpriseSnapshotFallback
      && snapshotSource != nil
      && (settings.stateDatabasePath.isEmpty
        || AIQuotaConfiguration.isUsableFile(
          settings.stateDatabasePath, expectedExtension: "vscdb"))

    guard hasProjects || hasSnapshot else {
      throw QuotaError.notConfigured(
        settings.useEnterpriseSnapshotFallback
          ? L10n.string("the Cursor projects folder or a valid state.vscdb")
          : L10n.string("the Cursor projects folder"))
    }

    var staleSnapshot: CursorSnapshotSummary?
    var sawAccessDenied = false
    var attemptedSource = false

    // 1. Fresh opt-in enterprise snapshot from state.vscdb.
    if hasSnapshot, let snapshotSource {
      attemptedSource = true
      do {
        let data = try await snapshotSource.snapshotJSON(at: settings.stateDatabasePath)
        try Task.checkCancellation()
        if let snapshot = CursorSnapshotParser.parse(data, containing: now) {
          let maxAge = TimeInterval(settings.snapshotMaxAgeHours) * 3600
          if now.timeIntervalSince(snapshot.fetchedAt) <= maxAge {
            return spendReading(snapshot, now: now, isStale: false)
          }
          staleSnapshot = snapshot
        }
      } catch is CancellationError {
        throw CancellationError()
      } catch QuotaError.accessDenied {
        sawAccessDenied = true
      } catch {
        // Snapshot is optional; fall through to local SDK stores.
      }
    }

    // 2. Local @cursor/sdk token counts for the current UTC billing month.
    var localSummaryWithoutBudget: CursorSDKUsageTotals?
    if hasProjects, let sdkSource {
      attemptedSource = true
      let month = BillingMonth(containing: now)
      do {
        let records = try await sdkSource.runs(in: settings.projectsDirectory, since: month.start)
        try Task.checkCancellation()
        if let summary = CursorSDKUsageParser.summarize(records, in: month) {
          if settings.monthlyTokenBudget > 0 {
            return tokenReading(summary, month: month, now: now)
          }
          localSummaryWithoutBudget = summary
        }
      } catch is CancellationError {
        throw CancellationError()
      } catch QuotaError.accessDenied {
        sawAccessDenied = true
      } catch {
        // Fall through to stale snapshot if available.
      }
    }

    // 3. Stale enterprise snapshot as last resort.
    if let staleSnapshot {
      return spendReading(staleSnapshot, now: now, isStale: true)
    }

    // Local runs exist, but without a budget we avoid showing a misleading 0% bar.
    if let localSummaryWithoutBudget {
      return QuotaReading(
        windows: [], fetchedAt: now, observedAt: localSummaryWithoutBudget.latestAt)
    }

    if sawAccessDenied, attemptedSource {
      throw QuotaError.accessDenied
    }
    throw QuotaError.noData(
      L10n.string("No Cursor / Grok Build usage data found for this month."))
  }

  private func spendReading(_ snapshot: CursorSnapshotSummary, now: Date, isStale: Bool)
    -> QuotaReading
  {
    let spentUSD = snapshot.spendCents / 100
    let limitUSD = snapshot.effectiveLimitCents / 100
    let tag = isStale ? L10n.string("stale snapshot") : L10n.string("cached snapshot")
    let detail = L10n.format(
      "%1$@ / %2$@ · %3$@ tokens · %4$@",
      quotaDollars(spentUSD), quotaDollars(limitUSD),
      CursorTokenFormatter.format(snapshot.totalTokens), tag)
    let window = QuotaWindow(
      id: Self.spendWindowID,
      label: L10n.string("This month (plan spend)"),
      usedFraction: snapshot.spendCents / snapshot.effectiveLimitCents,
      resetsAt: snapshot.periodEnd,
      detail: detail)
    return QuotaReading(windows: [window], fetchedAt: now, observedAt: snapshot.fetchedAt)
  }

  private func tokenReading(_ summary: CursorSDKUsageTotals, month: BillingMonth, now: Date)
    -> QuotaReading
  {
    let budget = settings.monthlyTokenBudget
    let detail = L10n.format(
      "%1$@ / %2$@ tokens · SDK/T3",
      CursorTokenFormatter.format(summary.totalTokens),
      CursorTokenFormatter.format(budget))
    let window = QuotaWindow(
      id: Self.tokensWindowID,
      label: L10n.string("This month (local tokens)"),
      usedFraction: summary.totalTokens / budget,
      resetsAt: month.end,
      detail: detail)
    return QuotaReading(windows: [window], fetchedAt: now, observedAt: summary.latestAt)
  }
}
