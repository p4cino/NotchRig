import DevHubCore
import Foundation
import Synchronization
import Testing

@testable import PluginAIAgents
@testable import PluginJira

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

actor InMemoryKeychain: KeychainStore {
  private(set) var secrets: [KeychainItem: String]
  private(set) var accessCount = 0

  init(_ secrets: [KeychainItem: String] = [:]) {
    self.secrets = secrets
  }

  func secret(for item: KeychainItem) -> String? {
    accessCount += 1
    return secrets[item]
  }

  func setSecret(_ secret: String, for item: KeychainItem) {
    accessCount += 1
    secrets[item] = secret
  }

  func removeSecret(for item: KeychainItem) {
    accessCount += 1
    secrets[item] = nil
  }
}

/// Answers requests from a closure and records them.
actor StubHTTPClient: HTTPClient {
  struct Answer: Sendable {
    var status = 200
    var body = "{}"
  }

  private(set) var requests: [URLRequest] = []
  private let answer: @Sendable (URLRequest) -> Answer

  init(answer: @escaping @Sendable (URLRequest) -> Answer = { _ in Answer() }) {
    self.answer = answer
  }

  func send(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
    requests.append(request)
    let answer = answer(request)
    let url = try #require(request.url)
    let response = try #require(
      HTTPURLResponse(url: url, statusCode: answer.status, httpVersion: nil, headerFields: nil))
    return (Data(answer.body.utf8), response)
  }
}

/// Plays back a program's output. Lines written to its input are recorded.
final class ScriptedProcesses: ProcessRunning {
  private struct Log {
    var commands: [ProcessCommand] = []
    var input: [String] = []
  }

  private let log = Mutex(Log())
  private let script: [ProcessEvent]
  /// Holds back the rest of the script after the first event until this many input lines arrived.
  private let awaitedInputLines: Int

  init(_ script: [ProcessEvent] = [], awaitedInputLines: Int = 0) {
    self.script = script
    self.awaitedInputLines = awaitedInputLines
  }

  var commands: [ProcessCommand] { log.withLock { $0.commands } }
  var input: [String] { log.withLock { $0.input } }

  func events(
    of command: ProcessCommand, input: AsyncStream<Data>?
  ) -> AsyncThrowingStream<ProcessEvent, any Error> {
    log.withLock { $0.commands.append(command) }
    return AsyncThrowingStream { continuation in
      let task = Task {
        if let first = script.first { continuation.yield(first) }
        if let input, awaitedInputLines > 0 {
          var count = 0
          for await data in input {
            log.withLock { $0.input.append(String(decoding: data, as: UTF8.self)) }
            count += 1
            if count == awaitedInputLines { break }
          }
        }
        for event in script.dropFirst() { continuation.yield(event) }
        continuation.finish()
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }
}

/// An agent whose behavior is a closure.
struct ScriptedAgent: AgentRunner {
  typealias Emit = @Sendable (AgentEvent) -> Void

  let behavior: @Sendable (AgentRun, Emit) async throws -> Void

  func events(for run: AgentRun) -> AsyncThrowingStream<AgentEvent, any Error> {
    AsyncThrowingStream { continuation in
      let task = Task {
        do {
          try await behavior(run) { continuation.yield($0) }
          continuation.finish()
        } catch {
          continuation.finish(throwing: error)
        }
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }
}

/// Polls because the work under test involves real processes, which no test clock controls.
@MainActor
func waitUntil(
  timeout: Duration = .seconds(20), sourceLocation: SourceLocation = #_sourceLocation,
  _ condition: () async -> Bool
) async throws {
  let deadline = ContinuousClock.now + timeout
  while await !condition() {
    try #require(ContinuousClock.now < deadline, "Timed out", sourceLocation: sourceLocation)
    try await Task.sleep(for: .milliseconds(10))
  }
}

/// Fails the test instead of force-unwrapping.
func issueKey(_ text: String) throws -> IssueKey {
  try #require(IssueKey(text))
}

/// Carries a value out of a `@Sendable` closure.
final class Box<Value: Sendable>: Sendable {
  private let storage = Mutex<Value?>(nil)

  var value: Value? { storage.withLock { $0 } }

  func set(_ value: Value) {
    storage.withLock { $0 = value }
  }
}
