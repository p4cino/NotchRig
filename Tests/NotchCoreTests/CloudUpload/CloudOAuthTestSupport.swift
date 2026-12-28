import Foundation
import NotchPluginSDK
import PluginKeychain
import Synchronization

@testable import PluginCloudUpload

/// Deterministic "randomness": every call continues a counter, so verifier and state differ.
final class CloudOAuthFakeRandom: CloudOAuthRandomSource, Sendable {
  private let counter = Mutex<Int>(0)

  func bytes(count: Int) -> [UInt8] {
    let start = counter.withLock { value -> Int in
      defer { value += count }
      return value
    }
    return (0..<count).map { UInt8((start + $0 * 7 + 3) % 256) }
  }
}

@MainActor
final class CloudOAuthFakeSession: CloudOAuthRedirectSession {
  let port: UInt16
  let expectedState: String
  private(set) var closeCount = 0
  private var continuation: CheckedContinuation<CloudOAuthCallback, any Error>?
  private var pending: CloudOAuthCallback?

  init(port: UInt16, expectedState: String) {
    self.port = port
    self.expectedState = expectedState
  }

  /// What the browser's redirect would deliver.
  func deliver(_ callback: CloudOAuthCallback) {
    if let continuation {
      self.continuation = nil
      continuation.resume(returning: callback)
    } else {
      pending = callback
    }
  }

  func awaitCallback() async throws -> CloudOAuthCallback {
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        if let pending {
          self.pending = nil
          continuation.resume(returning: pending)
        } else if closeCount > 0 {
          continuation.resume(throwing: CancellationError())
        } else {
          self.continuation = continuation
        }
      }
    } onCancel: {
      Task { @MainActor [weak self] in self?.close() }
    }
  }

  func close() {
    closeCount += 1
    continuation?.resume(throwing: CancellationError())
    continuation = nil
  }
}

@MainActor
final class CloudOAuthFakeListener: CloudOAuthRedirectListening {
  var failure: (any Error)?
  private(set) var openCount = 0
  private(set) var sessions: [CloudOAuthFakeSession] = []
  var port: UInt16 = 54321

  func open(expectedState: String) async throws -> any CloudOAuthRedirectSession {
    openCount += 1
    if let failure { throw failure }
    let session = CloudOAuthFakeSession(port: port, expectedState: expectedState)
    sessions.append(session)
    return session
  }
}

@MainActor
final class CloudOAuthFakeBrowser: CloudOAuthBrowserOpening {
  var result = true
  private(set) var opened: [URL] = []
  /// Runs when the page "opens", like the user finishing sign-in.
  var onOpen: (@MainActor (URL) -> Void)?

  func open(_ url: URL) -> Bool {
    opened.append(url)
    onOpen?(url)
    return result
  }

  var lastQuery: [String: String] {
    guard let url = opened.last,
      let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
    else { return [:] }
    return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
  }
}

enum CloudOAuthTestSleep {
  /// The timer never fires; the flow cancels it when the wait ends.
  static let never: CloudOAuthFlow.Sleeper = { _ in
    try await Task.sleep(for: .seconds(86_400))
  }
  /// The timer fires at once: the two minutes are over.
  static let immediate: CloudOAuthFlow.Sleeper = { _ in }
}

enum CloudOAuthTestJSON {
  static func token(
    access: String = "ya29.NEW_ACCESS",
    refresh: String? = "1//REFRESH",
    expiresIn: Double = 3599,
    scope: String? = nil,
    tokenType: String = "Bearer"
  ) -> Data {
    var object: [String: Any] = [
      "access_token": access, "token_type": tokenType, "expires_in": expiresIn,
    ]
    if let refresh { object["refresh_token"] = refresh }
    if let scope { object["scope"] = scope }
    return (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
  }

  static func error(_ code: String, description: String = "secret detail") -> Data {
    Data(#"{"error":"\#(code)","error_description":"\#(description)"}"#.utf8)
  }

  static func formFields(_ body: Data) -> [String: String] {
    var result: [String: String] = [:]
    for pair in String(decoding: body, as: UTF8.self).split(separator: "&") {
      let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
      guard parts.count == 2 else { continue }
      result[String(parts[0])] = String(parts[1]).removingPercentEncoding ?? ""
    }
    return result
  }
}
