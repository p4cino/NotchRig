import Foundation
import NotchPluginSDK
import OAuthLoopback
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
final class CloudOAuthFakeSession: OAuthLoopbackSession {
  let redirectURI: String
  private(set) var closeCount = 0
  private var pending: [URL] = []
  private var waiter:
    (continuation: CheckedContinuation<URL, any Error>, accepts: @Sendable (URL) -> Bool)?

  init(port: UInt16) {
    redirectURI = "http://127.0.0.1:\(port)/callback"
  }

  /// A request that reaches the listener. Like the real one it hands over only the first request
  /// that the plugin accepts (its state matches) and ignores the others.
  func deliver(_ url: URL) {
    if let waiter {
      if waiter.accepts(url) {
        self.waiter = nil
        waiter.continuation.resume(returning: url)
      }
    } else {
      pending.append(url)
    }
  }

  func callback(accepting accepts: @escaping @Sendable (URL) -> Bool) async throws -> URL {
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        if let match = pending.first(where: accepts) {
          pending.removeAll()
          continuation.resume(returning: match)
        } else if closeCount > 0 {
          continuation.resume(throwing: CancellationError())
        } else {
          waiter = (continuation, accepts)
        }
      }
    } onCancel: {
      Task { @MainActor [weak self] in self?.close() }
    }
  }

  func close() {
    closeCount += 1
    waiter?.continuation.resume(throwing: CancellationError())
    waiter = nil
  }
}

@MainActor
final class CloudOAuthFakeListener: OAuthLoopbackListening {
  var failure: (any Error)?
  private(set) var openCount = 0
  private(set) var sessions: [CloudOAuthFakeSession] = []
  var port: UInt16 = 54321

  func open() async throws -> any OAuthLoopbackSession {
    openCount += 1
    if let failure { throw failure }
    let session = CloudOAuthFakeSession(port: port)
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

  /// The `state` of the sign-in page that was opened last.
  var lastState: String { lastQuery["state"] ?? "" }

  /// The redirect that the real browser would send back for the page that was opened last.
  func redirect(code: String? = "AUTH-CODE", error: String? = nil, state: String? = nil) -> URL {
    var items = [URLQueryItem(name: "state", value: state ?? lastState)]
    if let code { items.append(URLQueryItem(name: "code", value: code)) }
    if let error { items.append(URLQueryItem(name: "error", value: error)) }
    var components = URLComponents(string: lastQuery["redirect_uri"] ?? "")
    components?.queryItems = items
    return components?.url ?? URL(fileURLWithPath: "/")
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
