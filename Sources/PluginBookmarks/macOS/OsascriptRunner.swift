#if os(macOS)
  import Foundation
  import Synchronization

  /// Runs one AppleScript with `/usr/bin/osascript -e <source>`.
  ///
  /// The source is one of the four constants of `BrowserCaptureScript`, passed as a single
  /// argument to a process that is never given a shell. The process is killed when the task is
  /// cancelled, when it runs longer than `timeout` (a hung browser; AppleScript's own timeout is
  /// shorter) and when it prints more than `maximumOutputBytes`.
  struct OsascriptRunner: Sendable {
    static let timeout: Duration = .seconds(10)
    static let maximumOutputBytes = 256 * 1024
    static let maximumErrorBytes = 16 * 1024

    /// The only entry point the plugin uses: a script is one of the four constants.
    func run(_ script: BrowserCaptureScript) async throws -> String {
      try await execute(source: script.source)
    }

    /// Runs any source. Internal so that tests can exercise the process handling with scripts
    /// that touch no application; the plugin itself only calls `run(_:)`.
    func execute(source: String) async throws -> String {
      let child = Child(source: source)
      let watchdog = Task {
        try? await Task.sleep(for: Self.timeout)
        guard !Task.isCancelled else { return }
        child.stop(because: .timedOut)
      }
      defer { watchdog.cancel() }

      async let output = Self.drain(
        child.standardOutput, limit: Self.maximumOutputBytes, child: child)
      async let errorOutput = Self.drain(
        child.standardError, limit: Self.maximumErrorBytes, child: nil)  // keeps reading, discards

      let status: Int32 = try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
          do {
            try child.start { continuation.resume(returning: $0) }
          } catch {
            continuation.resume(throwing: error)
          }
        }
      } onCancel: {
        child.stop(because: .cancelled)
      }
      let (data, errorData) = await (output, errorOutput)

      try Task.checkCancellation()
      switch child.stopReason {
      case .timedOut: throw BrowserScriptFailure.timedOut
      case .outputTooLarge: throw BrowserScriptFailure.outputTooLarge
      case .cancelled: throw CancellationError()
      case nil: break
      }
      guard status == 0 else {
        throw OsascriptDiagnostics.failure(
          fromErrorOutput: String(decoding: errorData, as: UTF8.self))
      }
      return String(decoding: data, as: UTF8.self)
    }

    /// Reads a pipe to its end on a dispatch thread, so a script that prints a lot can never fill
    /// the pipe and stall. Past `limit` it stops the child (`child`) or, without one, keeps
    /// reading and discards, so the child never blocks on a full pipe.
    private static func drain(_ handle: FileHandle, limit: Int, child: Child?) async -> Data {
      await withCheckedContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async {
          var data = Data()
          var isOver = false
          while let chunk = try? handle.read(upToCount: 8192), !chunk.isEmpty {
            if isOver { continue }
            if data.count + chunk.count > limit {
              isOver = true
              child?.stop(because: .outputTooLarge)
              if child != nil { break }
              continue
            }
            data.append(chunk)
          }
          continuation.resume(returning: data)
        }
      }
    }
  }

  /// One `osascript` process. Safe to stop from any thread.
  private final class Child: Sendable {
    enum StopReason: Sendable {
      case timedOut
      case outputTooLarge
      case cancelled
    }

    private struct Parts {
      let process: Process
      let standardOutput: Pipe
      let standardError: Pipe
    }

    private struct State {
      var reason: StopReason?
      var isStarted = false
      var isFinished = false
    }

    let standardOutput: FileHandle
    let standardError: FileHandle
    private let parts: Mutex<Parts>
    private let state = Mutex(State())

    init(source: String) {
      let process = Process()
      process.executableURL = URL(filePath: "/usr/bin/osascript")
      process.arguments = ["-e", source]
      process.standardInput = FileHandle.nullDevice
      let output = Pipe()
      let error = Pipe()
      process.standardOutput = output
      process.standardError = error
      standardOutput = output.fileHandleForReading
      standardError = error.fileHandleForReading
      parts = Mutex(Parts(process: process, standardOutput: output, standardError: error))
    }

    var stopReason: StopReason? { state.withLock { $0.reason } }

    /// Starts the process. Throws `CancellationError` if it was stopped before it started.
    func start(onExit: @escaping @Sendable (Int32) -> Void) throws {
      do {
        try state.withLock { state in
          if state.reason != nil { throw CancellationError() }
          state.isStarted = true
        }
        try parts.withLock { parts in
          parts.process.terminationHandler = { [weak self] process in
            self?.state.withLock { $0.isFinished = true }
            onExit(process.terminationStatus)
          }
          do {
            try parts.process.run()
          } catch {
            throw BrowserScriptFailure.launchFailed
          }
          // A stop that arrived while the process was being launched found nothing to kill.
          if state.withLock({ $0.reason }) != nil {
            kill(parts.process.processIdentifier, SIGKILL)
          }
        }
      } catch {
        closeWriteEnds()
        throw error
      }
      // The parent's copy of the write ends must close, or reading never reaches the end.
      closeWriteEnds()
    }

    /// Stops a process that is still running. A process that already finished keeps its result,
    /// except that too much output is always recorded: the data read is cut off.
    func stop(because reason: StopReason) {
      let shouldKill = state.withLock { state in
        guard !state.isFinished || reason == .outputTooLarge else { return false }
        if state.reason == nil { state.reason = reason }
        return state.isStarted && !state.isFinished
      }
      guard shouldKill else { return }
      parts.withLock { parts in
        // SIGKILL, not `terminate()` (SIGTERM): a child started from a concurrency thread may
        // never see SIGTERM, and `osascript` has nothing to clean up.
        if parts.process.isRunning { kill(parts.process.processIdentifier, SIGKILL) }
      }
    }

    private func closeWriteEnds() {
      parts.withLock { parts in
        try? parts.standardOutput.fileHandleForWriting.close()
        try? parts.standardError.fileHandleForWriting.close()
      }
    }
  }
#endif
