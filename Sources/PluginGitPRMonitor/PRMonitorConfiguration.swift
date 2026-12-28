import DevHubCore
import Foundation

/// Supported hosting providers for pull / merge request monitoring.
enum PRProviderKind: String, CaseIterable, Codable, Sendable {
  case github
  case gitlab

  var title: String {
    switch self {
    case .github: "GitHub"
    case .gitlab: "GitLab"
    }
  }
}

/// Non-secret settings. Tokens are stored only in the Keychain.
struct PRMonitorConfiguration: Hashable, Codable, Sendable {
  static let intervalRange = 60...3600
  static let defaultInterval = 120
  static let maximumRepositories = 20
  static let maximumGitLabPathSegments = 20
  static let defaultGitLabBaseURL = "https://gitlab.com"

  /// Active provider. Defaults to GitHub for backwards compatibility.
  var provider: PRProviderKind = .github
  /// Base URL for GitLab REST API v4. Must be an HTTPS host with no path, query, fragment, or
  /// credentials.
  var gitlabBaseURL = Self.defaultGitLabBaseURL
  /// Seconds between polls. Never lower than a minute, so a typo cannot exhaust the rate limit.
  var refreshInterval = Self.defaultInterval
  /// `owner/name` (GitHub) or `group/subgroup/project` (GitLab) entries separated by commas,
  /// spaces or new lines. Empty means all.
  var repositories = ""
  var includeAuthored = true
  var includeReviewRequests = true
  /// Providers for which the user has saved a token. Until a provider is listed here, the plugin
  /// makes no request and does not touch that provider's Keychain item.
  var connectedProviders: Set<PRProviderKind> = []

  /// Whether the active provider has a saved token.
  var isConnected: Bool {
    get { connectedProviders.contains(provider) }
    set {
      if newValue {
        connectedProviders.insert(provider)
      } else {
        connectedProviders.remove(provider)
      }
    }
  }

  private enum CodingKeys: String, CodingKey {
    case provider
    case gitlabBaseURL
    case refreshInterval
    case repositories
    case includeAuthored
    case includeReviewRequests
    case isConnected
    case connectedProviders
  }

  init() {}

  /// Tolerates missing and unknown values from persisted preferences.
  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let defaults = Self()
    func read<Value: Decodable>(_ key: CodingKeys, or fallback: Value) -> Value {
      (try? container.decodeIfPresent(Value.self, forKey: key)) ?? fallback
    }
    provider = read(.provider, or: defaults.provider)
    gitlabBaseURL = read(.gitlabBaseURL, or: defaults.gitlabBaseURL)
    refreshInterval = read(.refreshInterval, or: defaults.refreshInterval)
    repositories = read(.repositories, or: defaults.repositories)
    includeAuthored = read(.includeAuthored, or: defaults.includeAuthored)
    includeReviewRequests = read(.includeReviewRequests, or: defaults.includeReviewRequests)
    if container.contains(.connectedProviders),
      let rawProviders = try? container.decodeIfPresent([String].self, forKey: .connectedProviders)
    {
      connectedProviders = Set(rawProviders.compactMap(PRProviderKind.init(rawValue:)))
    } else if read(.isConnected, or: false) {
      connectedProviders = [provider]
    }
  }

  func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(provider, forKey: .provider)
    try container.encode(gitlabBaseURL, forKey: .gitlabBaseURL)
    try container.encode(refreshInterval, forKey: .refreshInterval)
    try container.encode(repositories, forKey: .repositories)
    try container.encode(includeAuthored, forKey: .includeAuthored)
    try container.encode(includeReviewRequests, forKey: .includeReviewRequests)
    try container.encode(isConnected, forKey: .isConnected)
    let sortedProviders = connectedProviders.map(\.rawValue).sorted()
    try container.encode(sortedProviders, forKey: .connectedProviders)
  }

  var interval: TimeInterval {
    TimeInterval(
      min(max(refreshInterval, Self.intervalRange.lowerBound), Self.intervalRange.upperBound))
  }

  /// Canonical `https://host[:port]` URL for `gitlabBaseURL`, or `nil` when invalid.
  var validatedGitLabBaseURL: URL? {
    Self.validatedGitLabBaseURL(gitlabBaseURL)
  }

  private var entries: [String] {
    repositories
      .split(whereSeparator: { $0 == "," || $0.isWhitespace })
      .map(String.init)
  }

  /// Valid repository/project entries without duplicates, at most `maximumRepositories`.
  var repositoryList: [String] {
    var seen: Set<String> = []
    let valid = entries.filter { Self.isValidRepository($0, provider: provider) }.filter {
      seen.insert($0.lowercased()).inserted
    }
    return Array(valid.prefix(Self.maximumRepositories))
  }

  /// Entries that do not match the active provider's path syntax, so Settings can point them out.
  var invalidRepositoryEntries: [String] {
    entries.filter { !Self.isValidRepository($0, provider: provider) }
  }

  var fetchOptions: PRFetchOptions {
    PRFetchOptions(
      repositories: repositoryList,
      includeAuthored: includeAuthored,
      includeReviewRequests: includeReviewRequests,
      provider: provider,
      gitlabBaseURL: provider == .gitlab
        ? (validatedGitLabBaseURL?.absoluteString ?? "")
        : Self.defaultGitLabBaseURL
    )
  }

  /// Validates a repository path (`owner/name` for GitHub, or `group/subgroup/project` with
  /// 2+ segments for GitLab).
  static func isValidRepository(_ text: String, provider: PRProviderKind = .github) -> Bool {
    let parts = text.split(separator: "/", omittingEmptySubsequences: false)
    switch provider {
    case .github:
      guard parts.count == 2 else { return false }
    case .gitlab:
      guard (2...maximumGitLabPathSegments).contains(parts.count) else { return false }
    }
    return parts.allSatisfy { part in
      // `.` and `..` match the character set but are never names; the parser refuses them too.
      !part.isEmpty && part != "." && part != ".."
        && part.utf8.allSatisfy {
          (0x30...0x39).contains($0) || (0x41...0x5A).contains($0) || (0x61...0x7A).contains($0)
            || $0 == 0x2D || $0 == 0x2E || $0 == 0x5F
        }
    }
  }

  /// Validates a GitLab instance base URL and returns its canonical `https://host[:port]` form.
  ///
  /// Refuses non-HTTPS schemes, embedded credentials, paths other than a single trailing `/`,
  /// queries, fragments, backslashes, whitespace/control characters, `localhost`, and IP literals.
  static func validatedGitLabBaseURL(_ text: String) -> URL? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty,
      trimmed.utf8.allSatisfy({ (0x21...0x7E).contains($0) }),
      !trimmed.contains("\\"),
      !trimmed.contains("?"),
      !trimmed.contains("#"),
      trimmed.lowercased().hasPrefix("https://")
    else { return nil }

    var remainder = trimmed.dropFirst("https://".count)
    if let slashIndex = remainder.firstIndex(of: "/") {
      // Allow at most one trailing `/` and reject any non-empty path or `//`.
      guard slashIndex == remainder.index(before: remainder.endIndex) else { return nil }
      remainder = remainder[..<slashIndex]
    }
    let authority = String(remainder)
    guard !authority.isEmpty,
      !authority.contains("@"),
      !authority.contains("["),
      !authority.contains("]")
    else { return nil }

    let hostText: String
    let port: Int?
    if let colonIndex = authority.firstIndex(of: ":") {
      guard authority.lastIndex(of: ":") == colonIndex else { return nil }
      hostText = String(authority[..<colonIndex])
      let portText = String(authority[authority.index(after: colonIndex)...])
      guard !portText.isEmpty,
        portText.utf8.allSatisfy({ (0x30...0x39).contains($0) }),
        let parsedPort = Int(portText),
        (1...65535).contains(parsedPort)
      else { return nil }
      port = parsedPort == 443 ? nil : parsedPort
    } else {
      hostText = authority
      port = nil
    }

    let host = hostText.lowercased()
    guard isValidGitLabHost(host),
      let components = URLComponents(string: trimmed),
      components.scheme?.lowercased() == "https",
      components.user == nil,
      components.password == nil,
      components.query == nil,
      components.fragment == nil,
      components.path.isEmpty || components.path == "/",
      components.encodedHost?.lowercased() == host
    else { return nil }

    var canonical = URLComponents()
    canonical.scheme = "https"
    canonical.encodedHost = host
    canonical.port = port
    return canonical.url
  }

  /// Accepts ASCII LDH enterprise FQDNs and refuses `localhost`, `.localhost`, and numeric/IP
  /// literal tricks (decimal, octal, hex).
  private static func isValidGitLabHost(_ host: String) -> Bool {
    guard (1...253).contains(host.utf8.count),
      host != "localhost",
      !host.hasSuffix(".localhost")
    else { return false }

    let labels = host.split(separator: ".", omittingEmptySubsequences: false)
    guard labels.count >= 2 else { return false }
    for label in labels {
      guard (1...63).contains(label.utf8.count) else { return false }
      let bytes = Array(label.utf8)
      guard let first = bytes.first, let last = bytes.last,
        isASCIIAlphaNum(first), isASCIIAlphaNum(last),
        bytes.allSatisfy({ isASCIIAlphaNum($0) || $0 == 0x2D })
      else { return false }
    }

    // Require an alphabetic or punycode TLD to reject IPv4, octal, and hex literal forms.
    guard let tld = labels.last else { return false }
    let isAlphaTLD = tld.count >= 2 && tld.utf8.allSatisfy { (0x61...0x7A).contains($0) }
    let isPunycodeTLD = tld.hasPrefix("xn--") && tld.count > 4
    return isAlphaTLD || isPunycodeTLD
  }

  private static func isASCIIAlphaNum(_ byte: UInt8) -> Bool {
    (0x30...0x39).contains(byte) || (0x61...0x7A).contains(byte)
  }
}
