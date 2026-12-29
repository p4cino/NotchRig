import Foundation

/// The end of one Codex session file.
struct RolloutTail: Hashable, Sendable {
  /// Whole lines only: a line cut by the start of the window is already removed.
  var text: String
  var modifiedAt: Date
}

/// Reads session files. The real one lives in `macOS/`; tests use a fake.
protocol RolloutSource: Sendable {
  /// The ends of the most recently written `rollout-*.jsonl` files below `directory`, newest first.
  ///
  /// Throws `QuotaError.noData` when the folder does not exist or holds no session file, and
  /// `QuotaError.accessDenied` when macOS refuses to let the app in.
  func recentTails(in directory: String, limit: Int) async throws -> [RolloutTail]
}

/// The rate limits Codex recorded. The format is not documented by OpenAI and has varied between
/// versions, so every field is optional and anything unrecognised is skipped.
enum RolloutParser {
  struct Limits: Hashable {
    /// When the event was written.
    var at: Date
    var windows: [QuotaWindow]
  }

  /// The newest event of `text` that carries rate limits.
  ///
  /// Only numbers are read. Conversation text, tool output and any credential that may be in the
  /// file are parsed by `JSONSerialization` as part of a line but never looked at or kept.
  static func latestLimits(in text: String, modifiedAt: Date) -> Limits? {
    var newest: Limits?
    for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
      guard line.utf8.count <= RolloutLimits.maximumLineBytes, line.contains("rate_limits")
      else { continue }
      guard
        let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
        let limits = limits(in: object, modifiedAt: modifiedAt)
      else { continue }
      if newest == nil || limits.at >= newest!.at { newest = limits }
    }
    return newest
  }

  private static func limits(in object: [String: Any], modifiedAt: Date) -> Limits? {
    let candidates: [[String: Any]?] = [
      (object["payload"] as? [String: Any])?["rate_limits"] as? [String: Any],
      (object["msg"] as? [String: Any])?["rate_limits"] as? [String: Any],
      object["rate_limits"] as? [String: Any],
    ]
    guard let limits = candidates.compactMap({ $0 }).first else { return nil }
    // Relative resets are counted from the event, not from now: a stale event must keep
    // reporting the same end however often it is read.
    let at = timestamp(object["timestamp"]) ?? modifiedAt
    var windows = ["primary", "secondary"].compactMap { name in
      (limits[name] as? [String: Any]).flatMap { window(named: name, $0, at: at) }
    }
    // Two windows of the same length would share an id, and with it one alert and one row.
    if windows.count == 2, windows[0].id == windows[1].id {
      windows[0] = windows[0].renamed(id: "\(windows[0].id)-primary")
      windows[1] = windows[1].renamed(id: "\(windows[1].id)-secondary")
    }
    guard !windows.isEmpty else { return nil }
    return Limits(at: at, windows: windows)
  }

  private static func window(named name: String, _ values: [String: Any], at: Date) -> QuotaWindow?
  {
    guard let percent = number(values, ["used_percent", "usedPercent"]) else { return nil }
    let minutes = number(values, ["window_minutes", "windowMinutes", "windowDurationMins"])
      .flatMap { $0.isFinite && $0 > 0 && $0 < 1_000_000 ? Int($0) : nil }
    let resetsAt: Date?
    if let seconds = number(values, ["resets_at", "resetsAt"]), seconds.isFinite, seconds > 0 {
      resetsAt = Date(timeIntervalSince1970: seconds)
    } else if let seconds = number(values, ["resets_in_seconds", "resetsInSeconds"]),
      seconds.isFinite, seconds >= 0
    {
      resetsAt = at.addingTimeInterval(seconds)
    } else {
      resetsAt = nil
    }
    // The window's length, not its position in the file, names it: the order has changed before.
    let (id, label) = identity(minutes: minutes, fallback: name)
    return QuotaWindow(
      id: id, label: label, usedFraction: percent / 100, resetsAt: resetsAt,
      detail: L10n.format(
        "%1$@%% of the %2$@ limit", quotaNumber(min(max(percent, 0), 999)), label.lowercased()))
  }

  private static func identity(minutes: Int?, fallback: String) -> (id: String, label: String) {
    guard let minutes else {
      return (
        fallback,
        fallback == "primary" ? L10n.string("Short window") : L10n.string("Long window")
      )
    }
    switch minutes {
    case 300: return ("5h", L10n.string("5-hour"))
    case 10080: return ("weekly", L10n.string("Weekly"))
    case _ where minutes % 1440 == 0:
      return ("\(minutes)m", L10n.format("%lld-day", minutes / 1440))
    case _ where minutes % 60 == 0:
      return ("\(minutes)m", L10n.format("%lld-hour", minutes / 60))
    default: return ("\(minutes)m", L10n.format("%lld-minute", minutes))
    }
  }

  private static func number(_ values: [String: Any], _ keys: [String]) -> Double? {
    for key in keys {
      if let value = quotaDouble(values[key]) { return value }
    }
    return nil
  }

  private static func timestamp(_ value: Any?) -> Date? {
    guard let text = value as? String else { return nil }
    let fractional = ISO8601DateFormatter()
    fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let date = fractional.date(from: text) { return date }
    let plain = ISO8601DateFormatter()
    plain.formatOptions = [.withInternetDateTime]
    return plain.date(from: text)
  }
}

/// Bounds of what a reader may take from the user's disk.
enum RolloutLimits {
  /// Session files are long. Only their end matters, and a poll must stay cheap.
  static let tailBytes = 512 * 1024
  /// Tool output can make one line huge; such a line is not an event worth parsing.
  static let maximumLineBytes = 256 * 1024
  static let files = 5
}

/// Codex's own rate-limit windows, read from the newest session logs in a folder the user chose.
struct CodexRolloutProvider: QuotaProvider {
  let id = QuotaProviderID.codex
  let minimumInterval: TimeInterval = 300
  let source: any RolloutSource
  let directory: String

  func fetch(now: Date) async throws -> QuotaReading {
    guard AIQuotaConfiguration.isUsableDirectory(directory) else {
      throw QuotaError.notConfigured(L10n.string("the Codex log folder"))
    }
    let tails = try await source.recentTails(in: directory, limit: RolloutLimits.files)
    try Task.checkCancellation()
    var newest: RolloutParser.Limits?
    for tail in tails {
      guard let limits = RolloutParser.latestLimits(in: tail.text, modifiedAt: tail.modifiedAt)
      else { continue }
      // The newest event wins, whichever file it is in.
      if newest == nil || limits.at > newest!.at { newest = limits }
    }
    guard let newest else {
      throw QuotaError.noData(
        L10n.string(
          "The Codex logs hold no rate limits. Only sessions signed in with a ChatGPT plan record them."
        )
      )
    }
    // A window that ended since the last event has started over; what the log says is history.
    let current = newest.windows.filter { $0.resetsAt.map { $0 > now } ?? true }
    return QuotaReading(windows: current, fetchedAt: now, observedAt: newest.at)
  }
}
