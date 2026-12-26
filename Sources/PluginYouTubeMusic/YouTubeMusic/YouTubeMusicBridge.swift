import Foundation
import PluginMediaCore

/// Lifecycle and focus events for supported YouTube Music host browsers.
public enum YouTubeMusicBrowserEvent: Hashable, Sendable {
  case launched(YouTubeMusicBrowser)
  case terminated(YouTubeMusicBrowser)
  case deactivated(YouTubeMusicBrowser)
}

/// System boundary used by `YouTubeMusicProvider` to observe and script browsers.
@MainActor
public protocol YouTubeMusicBridge: AnyObject {
  func runningBrowsers() -> [YouTubeMusicBrowser]
  func startObserving(_ onEvent: @escaping @MainActor (YouTubeMusicBrowserEvent) -> Void)
  func stopObserving()
  func automationAccess(for browser: YouTubeMusicBrowser, askingUser: Bool) async
    -> AutomationAccess
  func run(_ script: YouTubeMusicCommandScript) async throws -> String
  func openYouTubeMusic(in browser: YouTubeMusicBrowser?) async throws
}
