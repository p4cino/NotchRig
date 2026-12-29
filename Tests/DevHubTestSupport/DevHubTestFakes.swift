import DevHubCore
import Foundation
import Synchronization
import Testing

public actor InMemoryKeychain: KeychainStore {
  public private(set) var secrets: [KeychainItem: String]
  public private(set) var accessCount = 0

  public init(_ secrets: [KeychainItem: String] = [:]) {
    self.secrets = secrets
  }

  public func secret(for item: KeychainItem) -> String? {
    accessCount += 1
    return secrets[item]
  }

  public func setSecret(_ secret: String, for item: KeychainItem) {
    accessCount += 1
    secrets[item] = secret
  }

  public func removeSecret(for item: KeychainItem) {
    accessCount += 1
    secrets[item] = nil
  }
}

/// Plays back a program's output. Lines written to its input are recorded.
public final class ScriptedProcesses: ProcessRunning {
  private struct Log {
    var commands: [ProcessCommand] = []
    var input: [String] = []
  }

  private let log = Mutex(Log())
  private let script: [ProcessEvent]
  /// Holds back the rest of the script after the first event until this many input lines arrived.
  private let awaitedInputLines: Int

  public init(_ script: [ProcessEvent] = [], awaitedInputLines: Int = 0) {
    self.script = script
    self.awaitedInputLines = awaitedInputLines
  }

  public var commands: [ProcessCommand] { log.withLock { $0.commands } }
  public var input: [String] { log.withLock { $0.input } }

  public func events(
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

/// Fails the test instead of force-unwrapping.
public func issueKey(_ text: String) throws -> IssueKey {
  try #require(IssueKey(text))
}
