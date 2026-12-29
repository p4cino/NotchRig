import Foundation
import Synchronization
import Testing

/// Polls because the work under test involves real processes, which no test clock controls.
@MainActor
public func waitUntil(
  timeout: Duration = .seconds(20), sourceLocation: SourceLocation = #_sourceLocation,
  _ condition: () async -> Bool
) async throws {
  let deadline = ContinuousClock.now + timeout
  while await !condition() {
    try #require(ContinuousClock.now < deadline, "Timed out", sourceLocation: sourceLocation)
    try await Task.sleep(for: .milliseconds(10))
  }
}

/// Carries a value out of a `@Sendable` closure.
public final class Box<Value: Sendable>: Sendable {
  private let storage = Mutex<Value?>(nil)

  public init() {}

  public var value: Value? { storage.withLock { $0 } }

  public func set(_ value: Value) {
    storage.withLock { $0 = value }
  }
}

/// Records URLs passed to an opener or revealer callback in tests.
@MainActor
public final class OpenedURLs {
  public private(set) var urls: [URL] = []

  public init() {}

  public func record(_ url: URL) {
    urls.append(url)
  }
}
