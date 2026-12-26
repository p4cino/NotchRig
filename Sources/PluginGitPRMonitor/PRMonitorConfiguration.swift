import DevHubCore
import Foundation

/// Non-secret settings. The token is stored only in the Keychain.
struct PRMonitorConfiguration: Hashable, Codable, Sendable {
  static let intervalRange = 60...3600
  static let defaultInterval = 120
  static let maximumRepositories = 20

  /// Seconds between polls. Never lower than a minute, so a typo cannot exhaust the rate limit.
  var refreshInterval = Self.defaultInterval
  /// `owner/name` entries separated by commas, spaces or new lines. Empty means all.
  var repositories = ""
  var includeAuthored = true
  var includeReviewRequests = true
  /// Set when the user saves a token. Until then the plugin makes no request and does not touch
  /// the Keychain, even after a restart.
  var isConnected = false

  init() {}

  /// Tolerates missing and unknown values from persisted preferences.
  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let defaults = Self()
    func read<Value: Decodable>(_ key: CodingKeys, or fallback: Value) -> Value {
      (try? container.decodeIfPresent(Value.self, forKey: key)) ?? fallback
    }
    refreshInterval = read(.refreshInterval, or: defaults.refreshInterval)
    repositories = read(.repositories, or: defaults.repositories)
    includeAuthored = read(.includeAuthored, or: defaults.includeAuthored)
    includeReviewRequests = read(.includeReviewRequests, or: defaults.includeReviewRequests)
    isConnected = read(.isConnected, or: defaults.isConnected)
  }

  var interval: TimeInterval {
    TimeInterval(
      min(max(refreshInterval, Self.intervalRange.lowerBound), Self.intervalRange.upperBound))
  }

  private var entries: [String] {
    repositories
      .split(whereSeparator: { $0 == "," || $0.isWhitespace })
      .map(String.init)
  }

  /// Valid `owner/name` entries without duplicates, at most `maximumRepositories`.
  var repositoryList: [String] {
    var seen: Set<String> = []
    let valid = entries.filter(Self.isValidRepository).filter {
      seen.insert($0.lowercased()).inserted
    }
    return Array(valid.prefix(Self.maximumRepositories))
  }

  /// Entries that are not `owner/name`, so Settings can point them out.
  var invalidRepositoryEntries: [String] {
    entries.filter { !Self.isValidRepository($0) }
  }

  var fetchOptions: PRFetchOptions {
    PRFetchOptions(
      repositories: repositoryList,
      includeAuthored: includeAuthored,
      includeReviewRequests: includeReviewRequests
    )
  }

  static func isValidRepository(_ text: String) -> Bool {
    let parts = text.split(separator: "/", omittingEmptySubsequences: false)
    guard parts.count == 2 else { return false }
    return parts.allSatisfy { part in
      // `.` and `..` match the character set but are never names; the parser refuses them too.
      !part.isEmpty && part != "." && part != ".."
        && part.utf8.allSatisfy {
          (0x30...0x39).contains($0) || (0x41...0x5A).contains($0) || (0x61...0x7A).contains($0)
            || $0 == 0x2D || $0 == 0x2E || $0 == 0x5F
        }
    }
  }
}
