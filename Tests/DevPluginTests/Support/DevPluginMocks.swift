import Foundation
import Testing

@testable import PluginAIAgents
@testable import PluginJira

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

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
