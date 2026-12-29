import Foundation

/// Fully validated specification for launching a single command.
struct TerminalProcessSpec: Equatable, Sendable {
  let executable: String
  let arguments: [String]
  let workingDirectory: String
  let environment: [String: String]
  let usedShellMode: Bool
}

/// Completion outcome of a terminal process run.
struct TerminalProcessResult: Equatable, Sendable {
  let exitCode: Int32
  let output: String
  let wasTruncated: Bool
  let wasCancelled: Bool
  let timedOut: Bool
}

/// Error launching a child process. Messages never include command arguments or output.
enum TerminalLaunchError: Error, Equatable, Sendable {
  case spawnFailed(errnoCode: Int32)
  case pipeFailed(errnoCode: Int32)
  case alreadyFinished

  var userMessage: String {
    switch self {
    case .spawnFailed(let code):
      L10n.format("Failed to launch process (errno %d).", code)
    case .pipeFailed(let code):
      L10n.format("Failed to create output pipe (errno %d).", code)
    case .alreadyFinished:
      L10n.string("Process has already finished.")
    }
  }
}

/// Live handle to one launched process group.
protocol TerminalProcessHandle: AnyObject, Sendable {
  /// Updates as bounded output arrives. Delivered off the reader thread via buffering stream.
  var outputSnapshots: AsyncStream<TerminalOutputSnapshot> { get }
  /// Suspends until the process exits and output draining completes.
  func waitForCompletion() async -> TerminalProcessResult
  /// Requests graceful stop: sends `SIGTERM` to the process group and escalates to `SIGKILL`
  /// after a short grace period if any process in the group survives.
  func cancel()
  /// Synchronously kills the process group immediately with `SIGKILL` (used in `stop()`).
  func killImmediately()
}

/// Snapshot emitted while a command is running.
struct TerminalOutputSnapshot: Equatable, Sendable {
  let output: String
  let wasTruncated: Bool
}

/// Launches processes according to `TerminalProcessSpec`. Replaced in tests with a fake runner.
protocol TerminalProcessRunner: Sendable {
  func launch(_ spec: TerminalProcessSpec) throws -> any TerminalProcessHandle
}
