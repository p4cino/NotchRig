import Foundation
import Synchronization

/// Runs a command-line tool with an argument array. No shell is involved, so file names are never
/// interpreted.
enum CommandLineTool {
  /// Returns the exit status. Cancelling the task kills the tool at once, so it must only write to
  /// files that nobody needs then. The call throws `CancellationError` after the tool has exited.
  static func run(
    _ executable: String,
    _ arguments: [String],
    in folder: URL
  ) async throws -> Int32 {
    let tool = RunningTool()
    let status = try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        tool.start(executable, arguments, in: folder, continuation)
      }
    } onCancel: {
      tool.cancel()
    }
    try Task.checkCancellation()
    return status
  }
}

/// Lets a cancellation handler, which may run on any thread, reach the process.
private final class RunningTool: Sendable {
  private enum State {
    case idle
    case running(Process)
    case finished
    case cancelled
  }

  private let state = Mutex(State.idle)

  func start(
    _ executable: String,
    _ arguments: [String],
    in folder: URL,
    _ exit: CheckedContinuation<Int32, any Error>
  ) {
    let startError: (any Error)? = state.withLock { state in
      if case .cancelled = state {
        return CancellationError()
      }
      let process = Process()
      process.executableURL = URL(filePath: executable)
      process.arguments = arguments
      process.currentDirectoryURL = folder
      // Inheriting the environment would let variables such as `ZIPOPT` add options. The locale
      // makes the tools treat file names as UTF-8.
      process.environment = ["LC_ALL": "C.UTF-8"]
      process.standardInput = FileHandle.nullDevice
      process.standardOutput = FileHandle.nullDevice
      process.standardError = FileHandle.nullDevice
      process.terminationHandler = { [weak self] finished in
        self?.state.withLock { state in
          if case .running = state {
            state = .finished
          }
        }
        let status =
          finished.terminationReason == .exit
          ? finished.terminationStatus
          : 128 + finished.terminationStatus
        exit.resume(returning: status)
      }
      do {
        try process.run()
        state = .running(process)
        return nil
      } catch {
        state = .finished
        return error
      }
    }
    if let startError {
      exit.resume(throwing: startError)
    }
  }

  func cancel() {
    state.withLock { state in
      if case .running(let process) = state, process.isRunning {
        let pid = process.processIdentifier
        if pid > 0 {
          // `terminate()` sends SIGTERM, which the tool never receives when it was launched from a
          // concurrency thread: it inherits that thread's mask of blocked signals.
          kill(pid, SIGKILL)
        }
      }
      state = .cancelled
    }
  }
}
