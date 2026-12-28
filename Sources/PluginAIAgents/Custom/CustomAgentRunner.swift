import DevHubCore
import Foundation

/// Runs a user-defined agent: the rendered program, with no standard input and a clean
/// environment.
///
/// It has no protocol for asking the user, so it never asks. It reads text lines and takes the
/// exit status as the result.
struct CustomAgentRunner: AgentRunner {
  /// What every program needs and nothing that could be a credential.
  static let basicVariables = [
    "PATH", "HOME", "USER", "LOGNAME", "LANG", "LC_ALL", "LC_CTYPE", "TMPDIR",
  ]

  let command: RenderedAgentCommand
  let tools: ToolEnvironment
  let processes: any ProcessRunning

  func events(for run: AgentRun) -> AsyncThrowingStream<AgentEvent, any Error> {
    AsyncThrowingStream { continuation in
      let task = Task {
        do {
          try await execute(run) { continuation.yield($0) }
          continuation.finish()
        } catch {
          continuation.finish(throwing: error)
        }
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }

  /// The ticket text goes only to the program's arguments. Of the app's environment, the program
  /// gets the basics and the names the user listed. The caller's own variables, such as the push
  /// guard, come last and cannot be overridden by those.
  func processCommand(for run: AgentRun) throws(ProcessError) -> ProcessCommand {
    let allowed = Set(Self.basicVariables + command.environmentNames)
    return ProcessCommand(
      executable: try tools.locate(command.executable),
      arguments: command.arguments,
      directory: run.directory,
      environment: tools.variables.filter { allowed.contains($0.key) }
        .merging(run.environment) { _, new in new })
  }

  private func execute(
    _ run: AgentRun, emit: @escaping @Sendable (AgentEvent) -> Void
  ) async throws {
    try Task.checkCancellation()
    let process = try processCommand(for: run)
    emit(.started(sessionID: ""))
    var decoder = GenericLineDecoder()
    var status: Int32?
    var errorLines: [String] = []
    for try await event in processes.events(of: process, input: nil) {
      switch event {
      case .outputLine(let line):
        decoder.events(from: line).forEach(emit)
      case .errorLine(let line):
        let line = line.logExcerpt
        guard !line.isEmpty else { continue }
        errorLines = errorLines.suffix(4) + [line]
        emit(.diagnostic(line))
      case .exited(let code):
        status = code
      }
    }
    try Task.checkCancellation()
    guard status == 0 else {
      throw AgentError.endedEarly(
        status: status ?? -1, message: errorLines.joined(separator: " ").truncated(to: 400))
    }
    emit(.finished(decoder.result))
  }
}
