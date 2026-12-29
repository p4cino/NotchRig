import Foundation

/// Outcome of executing a shortcut via `/usr/bin/shortcuts run -- <name>`.
public enum ShortcutsRunResult: Equatable, Sendable {
  case succeeded(output: String)
  case failed(exitCode: Int32, stderr: String)
  case cancelled
  case binaryUnavailable
}

/// Errors thrown while listing shortcuts.
public enum ShortcutsListError: Error, Equatable, Sendable, LocalizedError {
  case binaryUnavailable
  case failed(exitCode: Int32, stderr: String)
  case cancelled

  public var errorDescription: String? {
    switch self {
    case .binaryUnavailable:
      L10n.string("/usr/bin/shortcuts was not found.")
    case .failed(let exitCode, let stderr):
      stderr.isEmpty ? L10n.format("shortcuts list failed (exit %d).", exitCode) : stderr
    case .cancelled:
      L10n.string("Listing shortcuts was cancelled.")
    }
  }
}

/// Abstraction over `/usr/bin/shortcuts` execution.
///
/// Implementations must never invoke a shell and must terminate every active subprocess
/// (both `list` and `run`) via `SIGKILL` to its process group synchronously in `cancelAll()`.
public protocol ShortcutsRunner: Sendable {
  func listShortcuts() async throws -> [String]
  func runShortcut(named name: ValidatedShortcutName) async throws -> ShortcutsRunResult
  func cancelAll()
}
