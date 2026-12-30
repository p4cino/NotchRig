import Foundation

/// The "Usage" settings. Both switches are off until the user turns them on: the first one lets the
/// plugin read other apps' files, the second lets it fetch a public price table.
struct AIUsageSettings: Hashable, Codable, Sendable {
  static let retentionRange = 7...365
  static let defaultRetention = 92
  static let maximumAliasText = 4_000
  static let maximumAliases = 100

  /// Reads the local logs of the supported tools. Nothing is read while this is off.
  var tracksLocalUsage = false
  /// Fetches the LiteLLM price table when the user refreshes. Nothing is fetched while this is off.
  var refreshesPricesOnline = false
  var retentionDays = Self.defaultRetention {
    didSet { retentionDays = Self.clampedRetention(retentionDays) }
  }
  /// One `model name = priced model name` per line, for models the table does not know.
  var modelAliasText = "" {
    didSet {
      if modelAliasText.count > Self.maximumAliasText {
        modelAliasText = String(modelAliasText.prefix(Self.maximumAliasText))
      }
    }
  }

  init() {}

  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let defaults = Self()
    tracksLocalUsage =
      (try? container.decodeIfPresent(Bool.self, forKey: .tracksLocalUsage))
      ?? defaults.tracksLocalUsage
    refreshesPricesOnline =
      (try? container.decodeIfPresent(Bool.self, forKey: .refreshesPricesOnline))
      ?? defaults.refreshesPricesOnline
    retentionDays = Self.clampedRetention(
      (try? container.decodeIfPresent(Int.self, forKey: .retentionDays))
        ?? defaults.retentionDays)
    let text = (try? container.decodeIfPresent(String.self, forKey: .modelAliasText)) ?? ""
    modelAliasText = String(text.prefix(Self.maximumAliasText))
  }

  /// The aliases of `modelAliasText`: `name = target`, one per line. Blank lines, lines starting
  /// with `#` and lines without `=` are ignored.
  var aliases: [String: String] {
    var result: [String: String] = [:]
    for line in modelAliasText.split(whereSeparator: \.isNewline) {
      guard result.count < Self.maximumAliases, !line.hasPrefix("#"),
        let separator = line.firstIndex(of: "=")
      else { continue }
      let name = line[..<separator].trimmingCharacters(in: .whitespaces)
      let target = line[line.index(after: separator)...].trimmingCharacters(in: .whitespaces)
      guard (1...100).contains(name.count), (1...100).contains(target.count) else { continue }
      result[name] = target
    }
    return result
  }

  private static func clampedRetention(_ value: Int) -> Int {
    min(max(value, retentionRange.lowerBound), retentionRange.upperBound)
  }
}
