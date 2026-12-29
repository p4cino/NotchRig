import DevHubCore
import Foundation

/// Runs an agent CLI described by a template.
struct CLIAgentRunner: AgentRunner {
  /// Claude Code's tool for asking the user something. A notch has no room for a form.
  private static let questionTool = "AskUserQuestion"

  let template: RunnerTemplate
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

  private func execute(
    _ run: AgentRun, emit: @escaping @Sendable (AgentEvent) -> Void
  ) async throws {
    // Checked again before each run: a template can be stored by an older build, and the rule has
    // to hold for every runner, not only for those saved through the validator.
    if template.hasOptionInjectionRisk {
      throw AgentError.invalidRunnerArguments(template.name)
    }
    let command = try tools.command(
      template.executable,
      template.resolvedArguments(prompt: run.prompt, directory: run.directory),
      in: run.directory,
      adding: run.environment)
    let isInteractive = template.promptDelivery == .claudeControlProtocol
    let (input, inputContinuation) = AsyncStream<Data>.makeStream()
    let send: @Sendable (JSONValue) -> Void = {
      inputContinuation.yield(Data("\($0.text())\n".utf8))
    }
    defer { inputContinuation.finish() }
    if isInteractive {
      send(ClaudeControlProtocol.userMessage(run.prompt))
    }

    var parser = StreamJSONParser(format: template.format)
    var result: AgentResult?
    var status: Int32 = 0
    var errorLines: [String] = []
    // The group keeps reading events while an approval is open, and drops open approvals when the
    // agent ends.
    try await withThrowingDiscardingTaskGroup { group in
      for try await event in processes.events(of: command, input: isInteractive ? input : nil) {
        switch event {
        case .outputLine(let line):
          let parsed = parser.parse(line)
          if isInteractive, let json = parsed.json,
            let refusal = ClaudeControlProtocol.refusal(ofUnsupported: json)
          {
            send(refusal)
          }
          for event in parsed.events {
            if isInteractive, case .approvalRequested(let request) = event,
              request.toolName == Self.questionTool
            {
              send(Self.refusal(ofQuestion: request))
              emit(.diagnostic("The agent asked a question and was told to decide itself."))
              continue
            }
            emit(event)
            switch event {
            case .approvalRequested(let request) where isInteractive:
              group.addTask {
                let decision = await run.decide(request)
                guard !Task.isCancelled else { return }
                send(
                  ClaudeControlProtocol.answer(
                    to: request, decision, reason: "The user denied this action."))
              }
            case .finished(let final):
              result = final
              // Claude Code waits for more messages until its input is closed.
              inputContinuation.finish()
            default:
              break
            }
          }
        case .errorLine(let line):
          let line = line.logExcerpt
          guard !line.isEmpty else { continue }
          errorLines = errorLines.suffix(4) + [line]
          emit(.diagnostic(line))
        case .exited(let code):
          status = code
        }
      }
      group.cancelAll()
    }
    try Task.checkCancellation()

    let errorMessage = errorLines.joined(separator: " ").truncated(to: 400)
    guard let result else {
      throw AgentError.endedEarly(status: status, message: errorMessage)
    }
    guard result.isSuccess else { throw AgentError.failed(result.text.logExcerpt) }
    guard status == 0 else { throw AgentError.endedEarly(status: status, message: errorMessage) }
  }

  private static func refusal(ofQuestion request: ApprovalRequest) -> JSONValue {
    ClaudeControlProtocol.answer(
      to: request, .deny,
      reason: "Nobody can answer questions during this run. Make a reasonable assumption and "
        + "record it in your answer.")
  }
}
