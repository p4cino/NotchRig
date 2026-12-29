import Foundation

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif

/// Runs one short-lived child process. Arguments are passed as an array, never through a shell.
@MainActor
public final class Subprocess {
  public struct Result: Sendable {
    public let status: Int32
    public let output: String
    public let errorOutput: String

    public init(status: Int32, output: String, errorOutput: String) {
      self.status = status
      self.output = output
      self.errorOutput = errorOutput
    }
  }

  public enum SubprocessError: Error, Equatable {
    case timedOut
  }

  private let process = Process()

  private init(executable: URL, arguments: [String]) {
    process.executableURL = executable
    process.arguments = arguments
    process.standardInput = FileHandle.nullDevice
  }

  /// Waits for the process to finish. Cancelling the task kills the process.
  ///
  /// `timeout` is a hard deadline. Without one, a single `osascript` that never exits — an
  /// unanswered Automation consent dialog, or a player blocked on a modal sheet, which the generated
  /// `with timeout` does not cover once the process waits on the Apple Event reply — kept the
  /// process alive and, because the coordinator serializes playback commands, blocked every later
  /// play, pause and skip for that source until the plugin was disabled.
  public static func run(
    executable: URL, arguments: [String], timeout: Duration = .seconds(10)
  ) async throws -> Result {
    let subprocess = Subprocess(executable: executable, arguments: arguments)
    // A watchdog rather than a task group: the child is killed on timeout or cancellation, so a
    // hung `osascript` cannot outlive the deadline.
    let watchdog = Task { @MainActor in
      try? await Task.sleep(for: timeout)
      guard !Task.isCancelled else { return }
      subprocess.cancel()
    }
    defer { watchdog.cancel() }
    return try await withTaskCancellationHandler {
      try await subprocess.run()
    } onCancel: {
      Task { @MainActor in subprocess.cancel() }
    }
  }

  private func run() async throws -> Result {
    try Task.checkCancellation()
    let (output, errorOutput) = (Pipe(), Pipe())
    process.standardOutput = output
    process.standardError = errorOutput
    let (exit, exitContinuation) = AsyncStream.makeStream(of: Int32.self)
    process.terminationHandler = {
      exitContinuation.yield($0.terminationStatus)
      exitContinuation.finish()
    }
    try process.run()

    // Both pipes are drained while the process runs; a full one would block it forever.
    async let outputData = Self.readToEnd(output.fileHandleForReading)
    async let errorData = Self.readToEnd(errorOutput.fileHandleForReading)
    let texts = await (outputData, errorData)
    var status: Int32?
    for await value in exit {
      status = value
    }
    try Task.checkCancellation()
    guard let status else { throw CancellationError() }
    return Result(
      status: status,
      output: String(decoding: texts.0, as: UTF8.self),
      errorOutput: String(decoding: texts.1, as: UTF8.self)
    )
  }

  /// `terminate()` is not enough: the process can inherit a signal mask that blocks `SIGTERM` from
  /// the thread that started it. Use this type only for processes that need no cleanup.
  private func cancel() {
    let pid = process.processIdentifier
    if process.isRunning, pid > 0 {
      kill(pid, SIGKILL)
    }
  }

  /// Blocks a dispatch thread rather than one of the few threads that run Swift tasks.
  private nonisolated static func readToEnd(_ handle: FileHandle) async -> Data {
    await withCheckedContinuation { continuation in
      DispatchQueue.global(qos: .userInitiated).async {
        continuation.resume(returning: (try? handle.readToEnd()) ?? Data())
      }
    }
  }
}
