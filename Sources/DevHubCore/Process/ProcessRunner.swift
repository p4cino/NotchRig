import Foundation

/// Runs programs with `Foundation.Process`.
public struct ProcessRunner: ProcessRunning {
  private let gracePeriod: DispatchTimeInterval

  /// - Parameter gracePeriod: How long a cancelled program may take to clean up before it is
  ///   killed.
  public init(gracePeriod: DispatchTimeInterval = .seconds(5)) {
    self.gracePeriod = gracePeriod
  }

  public func events(
    of command: ProcessCommand, input: AsyncStream<Data>?
  ) -> AsyncThrowingStream<ProcessEvent, any Error> {
    AsyncThrowingStream { continuation in
      let task = Task {
        do {
          try await run(command, input: input) { continuation.yield($0) }
          continuation.finish()
        } catch {
          continuation.finish(throwing: error)
        }
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }

  private func run(
    _ command: ProcessCommand,
    input: AsyncStream<Data>?,
    emit: @escaping @Sendable (ProcessEvent) -> Void
  ) async throws {
    try command.validate()
    try Task.checkCancellation()

    let process = Process()
    process.executableURL = command.executable
    process.arguments = command.arguments
    process.environment = command.environment
    if let directory = command.directory {
      process.currentDirectoryURL = directory
    }
    let output = Pipe()
    let errorOutput = Pipe()
    process.standardOutput = output
    process.standardError = errorOutput
    let inputPipe = input.map { _ in Pipe() }
    process.standardInput = inputPipe ?? FileHandle.nullDevice

    let (signals, signalContinuation) = AsyncStream<Signal>.makeStream()
    let termination = ProcessTermination(gracePeriod: gracePeriod)
    process.terminationHandler = {
      termination.programDidExit()
      signalContinuation.yield(.exited($0.terminationStatus))
    }
    do {
      try process.run()
    } catch {
      let program = command.executable.lastPathComponent
      throw ProcessError.launchFailed(
        "Could not start \(program): \(error.localizedDescription)")
    }
    termination.didLaunch(pid: process.processIdentifier)
    let pipeReader = PipeReader(
      output: output.fileHandleForReading, errorOutput: errorOutput.fileHandleForReading
    ) { signalContinuation.yield(.pipe($0)) }
    let writer = input.flatMap { input in
      inputPipe.map { PipeWriter.start(copying: input, to: $0.fileHandleForWriting) }
    }

    // Unstructured, so that cancellation asks the program to stop and then still waits for it.
    let reader = Task {
      await collect(signals, continuation: signalContinuation, emit: emit)
    }
    await withTaskCancellationHandler {
      await reader.value
    } onCancel: {
      termination.terminate()
    }
    writer?.cancel()
    pipeReader.stop()
    withExtendedLifetime(process) {}
    try Task.checkCancellation()
  }

  // MARK: Output

  private enum Signal: Sendable {
    case pipe(PipeReader.Event)
    case exited(Int32)
    case drainingTimedOut
  }

  /// Emits lines until the program has exited and both pipes are drained.
  private func collect(
    _ signals: AsyncStream<Signal>,
    continuation: AsyncStream<Signal>.Continuation,
    emit: @Sendable (ProcessEvent) -> Void
  ) async {
    var output = LineSplitter()
    var errorOutput = LineSplitter()
    var openPipes: Set<PipeReader.Source> = [.output, .error]
    var exitStatus: Int32?
    loop: for await signal in signals {
      switch signal {
      case .pipe(.data(let data, .output)):
        for line in output.append(data) { emit(.outputLine(line)) }
      case .pipe(.data(let data, .error)):
        for line in errorOutput.append(data) { emit(.errorLine(line)) }
      case .pipe(.endOfFile(let source)):
        openPipes.remove(source)
      case .exited(let status):
        exitStatus = status
        // A background process the program left behind can hold the pipes open forever.
        DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(1)) {
          continuation.yield(.drainingTimedOut)
        }
      case .drainingTimedOut:
        openPipes.removeAll()
      }
      if exitStatus != nil, openPipes.isEmpty { break loop }
    }
    continuation.finish()
    if let line = output.finish() { emit(.outputLine(line)) }
    if let line = errorOutput.finish() { emit(.errorLine(line)) }
    if let exitStatus { emit(.exited(status: exitStatus)) }
  }
}
