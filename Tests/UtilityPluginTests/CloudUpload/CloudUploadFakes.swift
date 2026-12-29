import Foundation
import NotchCore
import NotchPluginSDK
import PluginKeychain
import Synchronization
import Testing

@testable import PluginCloudUpload

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

@MainActor
final class CloudUploadFakeHost: PluginHost {
  var activities: [String: LiveActivity] = [:]
  var commands: [PluginCommand] = []

  func publish(_ activity: LiveActivity, from plugin: PluginID) {
    activities[activity.key] = activity
  }

  func endActivity(key: String, from plugin: PluginID) {
    activities.removeValue(forKey: key)
  }

  func setCommands(_ commands: [PluginCommand], from plugin: PluginID) {
    self.commands = commands
  }
}

actor CloudUploadFakeKeychain: KeychainStore {
  private(set) var secrets: [KeychainItem: String] = [:]
  private(set) var readCount = 0
  private(set) var writeCount = 0

  init(_ initial: [KeychainItem: String] = [:]) {
    self.secrets = initial
  }

  func secret(for item: KeychainItem) -> String? {
    readCount += 1
    return secrets[item]
  }

  func setSecret(_ secret: String, for item: KeychainItem) {
    writeCount += 1
    secrets[item] = secret
  }

  func removeSecret(for item: KeychainItem) {
    secrets[item] = nil
  }
}

final class CloudUploadStubHTTPClient: CloudUploadHTTPClient, Sendable {
  struct Answer: Sendable {
    var status = 200
    var url: URL?
    var body: Data
    var delayNanoseconds: UInt64 = 0
  }

  private struct State: Sendable {
    var requests: [URLRequest] = []
    var bodies: [Data] = []
    var cancelCount = 0
    var queue: [Answer]
  }

  private let state: Mutex<State>

  init(answers: [Answer] = []) {
    self.state = Mutex(State(queue: answers))
  }

  var requests: [URLRequest] { state.withLock { $0.requests } }
  var bodies: [Data] { state.withLock { $0.bodies } }
  var cancelCount: Int { state.withLock { $0.cancelCount } }

  func send(
    _ request: URLRequest,
    body: Data,
    maxResponseBytes: Int
  ) async throws -> (Data, HTTPURLResponse) {
    let answer = state.withLock { s -> Answer in
      s.requests.append(request)
      s.bodies.append(body)
      return s.queue.isEmpty ? Answer(body: Data("{}".utf8)) : s.queue.removeFirst()
    }
    if answer.delayNanoseconds > 0 {
      try await Task.sleep(nanoseconds: answer.delayNanoseconds)
    }
    if answer.body.count > maxResponseBytes {
      throw CloudUploadError.responseTooLarge
    }
    let responseURL = try #require(answer.url ?? request.url)
    let response = try #require(
      HTTPURLResponse(
        url: responseURL,
        statusCode: answer.status,
        httpVersion: nil,
        headerFields: nil
      )
    )
    return (answer.body, response)
  }

  func cancelAll() {
    state.withLock { $0.cancelCount += 1 }
  }
}

struct CloudUploadFakeFileReader: CloudUploadFileReading {
  var result: Result<CloudUploadFilePayload, CloudUploadError>

  func readRegularFile(at url: URL, maxBytes: Int) async throws -> CloudUploadFilePayload {
    try result.get()
  }
}
