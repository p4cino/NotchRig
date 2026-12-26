import Foundation
import PluginMediaCore

@testable import PluginTimers

/// Stands in for a player app and for macOS. Records everything a provider does to them.
@MainActor
final class FakePlayerBridge: PlayerBridge {
  var isRunning = true
  var access = AutomationAccess.granted
  /// What the user answers when asked.
  var answer = AutomationAccess.granted
  /// Result of every script that reads the state.
  var stateOutput = ""
  var artworkOutput = ""
  var isInstalled = true
  var commandError: MediaError?
  /// While `true`, scripts and prompts stay unanswered until `release()`, even if cancelled.
  var isHolding = false

  private(set) var promptCount = 0
  private(set) var launchCount = 0
  private(set) var scripts: [PlayerScript] = []
  private var onEvent: (@MainActor (PlayerEvent) -> Void)?
  private var held: [CheckedContinuation<Void, Never>] = []

  var isObserved: Bool { onEvent != nil }
  var stateReadCount: Int { scripts.count(where: Self.isStateScript) }
  var commandScripts: [PlayerScript] { scripts.filter { !Self.isStateScript($0) } }

  private static func isStateScript(_ script: PlayerScript) -> Bool {
    script.source.contains("playerStatus")
  }

  func send(_ event: PlayerEvent) {
    onEvent?(event)
  }

  func notify(_ values: [String: String]) {
    send(.notification(PlayerNotification(values)))
  }

  func quit() {
    isRunning = false
    send(.terminated)
  }

  func release() {
    isHolding = false
    let continuations = held
    held.removeAll()
    for continuation in continuations {
      continuation.resume()
    }
  }

  // MARK: PlayerBridge

  func launch() async throws {
    guard isInstalled else { throw MediaError.playerNotInstalled }
    launchCount += 1
  }

  func startObserving(_ onEvent: @escaping @MainActor (PlayerEvent) -> Void) {
    self.onEvent = onEvent
  }

  func stopObserving() {
    onEvent = nil
  }

  func automationAccess(askingUser: Bool) async -> AutomationAccess {
    if askingUser, access == .undetermined {
      promptCount += 1
      await waitWhileHolding()
      access = answer
    }
    return access
  }

  func run(_ script: PlayerScript) async throws -> String {
    scripts.append(script)
    let isStateScript = Self.isStateScript(script)
    let output = isStateScript ? stateOutput : artworkOutput
    await waitWhileHolding()
    if !isStateScript, let commandError {
      throw commandError
    }
    return output
  }

  private func waitWhileHolding() async {
    guard isHolding else { return }
    await withCheckedContinuation { held.append($0) }
  }
}

extension FakePlayerBridge {
  /// Builds the result of a state script.
  nonisolated static func state(
    _ state: String,
    id: String = "",
    title: String = "",
    artist: String = "",
    album: String = "",
    duration: Int? = nil,
    position: Int? = nil,
    artwork: String = ""
  ) -> String {
    [
      state, id, title, artist, album, duration.map(String.init) ?? "",
      position.map(String.init) ?? "", artwork,
    ].joined(separator: String(PlayerScript.fieldSeparator))
  }
}

extension TestClock {
  var mediaClock: MediaClock {
    let time = timeSource
    return MediaClock(now: time.now, sleep: time.sleep)
  }
}
