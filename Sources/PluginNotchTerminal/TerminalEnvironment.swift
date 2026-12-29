import Foundation

/// Errors while preparing the sanitized environment or working directory for a command.
enum TerminalEnvironmentError: Error, Equatable, Sendable {
  case missingHomeDirectory
  case invalidWorkingDirectory(reason: String)
}

/// Checks whether a path exists on disk and is a directory. Replaced in tests.
protocol TerminalDirectoryValidator: Sendable {
  func isExistingDirectory(path: String) -> Bool
  func isExecutableRegularFile(path: String) -> Bool
}

/// Builds the minimal sanitized environment and validates working directories for child processes.
struct TerminalEnvironment: Sendable {
  static let defaultSearchPath = [
    "/opt/homebrew/bin",
    "/usr/local/bin",
    "/usr/bin",
    "/bin",
    "/usr/sbin",
    "/sbin",
  ]

  static let defaultTerm = "dumb"
  static let defaultLang = "en_US.UTF-8"

  /// Builds a minimal environment containing only `PATH`, `HOME`, `USER`, `LANG`, `TERM`, and
  /// `TMPDIR`. Empty, relative, colon-containing, or NUL-containing entries are dropped.
  static func sanitizedEnvironment(from hostEnvironment: [String: String]) -> [String: String] {
    var result: [String: String] = [:]

    let rawPath = hostEnvironment["PATH"] ?? ""
    var seenPathEntries: Set<String> = []
    let candidates =
      rawPath.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
      + defaultSearchPath
    let cleanPathEntries = candidates.filter { entry in
      guard !entry.isEmpty,
        entry.hasPrefix("/"),
        !entry.contains(":"),
        !entry.utf8.contains(0),
        !entry.contains("\n"),
        !entry.contains("\r")
      else { return false }
      return seenPathEntries.insert(entry).inserted
    }
    result["PATH"] = cleanPathEntries.joined(separator: ":")

    if let home = sanitizeValue(hostEnvironment["HOME"]), home.hasPrefix("/") {
      result["HOME"] = home
    }
    if let user = sanitizeValue(hostEnvironment["USER"]) {
      result["USER"] = user
    }
    if let lang = sanitizeValue(hostEnvironment["LANG"]) {
      result["LANG"] = lang
    } else {
      result["LANG"] = defaultLang
    }
    // The notch output view is non-interactive and strips ANSI sequences.
    result["TERM"] = defaultTerm
    if let tmpdir = sanitizeValue(hostEnvironment["TMPDIR"]), tmpdir.hasPrefix("/") {
      result["TMPDIR"] = tmpdir
    } else {
      result["TMPDIR"] = "/tmp"
    }

    return result
  }

  /// Extracts the sanitized search path directories from a sanitized environment dictionary.
  static func searchPathEntries(from environment: [String: String]) -> [String] {
    guard let raw = environment["PATH"] else { return defaultSearchPath }
    return raw.split(separator: ":", omittingEmptySubsequences: false)
      .map(String.init)
      .filter { !$0.isEmpty && $0.hasPrefix("/") && !$0.utf8.contains(0) }
  }

  /// Default working directory derived from the host environment's `HOME`.
  static func defaultWorkingDirectory(from hostEnvironment: [String: String]) -> String {
    if let home = sanitizeValue(hostEnvironment["HOME"]), home.hasPrefix("/") {
      return home
    }
    return "/tmp"
  }

  /// Validates that `workingDirectory` is non-empty, absolute, free of NUL bytes, and names an
  /// existing directory. A leading `~` is expanded using the sanitized `HOME` value.
  static func validateWorkingDirectory(
    _ workingDirectory: String,
    hostEnvironment: [String: String],
    validator: any TerminalDirectoryValidator
  ) throws(TerminalEnvironmentError) -> String {
    let trimmed = workingDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      throw .invalidWorkingDirectory(reason: L10n.string("Working directory cannot be empty."))
    }
    guard !trimmed.utf8.contains(0), !trimmed.contains("\n"), !trimmed.contains("\r") else {
      throw .invalidWorkingDirectory(
        reason: L10n.string("Working directory contains invalid characters."))
    }

    let expanded: String
    if trimmed == "~" || trimmed.hasPrefix("~/") {
      guard let home = sanitizeValue(hostEnvironment["HOME"]), home.hasPrefix("/") else {
        throw .missingHomeDirectory
      }
      expanded = trimmed == "~" ? home : home + String(trimmed.dropFirst())
    } else {
      expanded = trimmed
    }

    guard expanded.hasPrefix("/") else {
      throw .invalidWorkingDirectory(
        reason: L10n.string("Working directory must be an absolute path."))
    }
    guard validator.isExistingDirectory(path: expanded) else {
      throw .invalidWorkingDirectory(
        reason: L10n.string("Working directory does not exist or is not a folder."))
    }
    return expanded
  }

  private static func sanitizeValue(_ raw: String?) -> String? {
    guard let raw, !raw.isEmpty, !raw.utf8.contains(0), !raw.contains("\n"), !raw.contains("\r")
    else { return nil }
    return raw
  }
}
