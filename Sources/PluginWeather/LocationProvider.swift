import Foundation

enum LocationAuthorization: Hashable, Sendable {
  case authorized
  /// The user refused. Only System Settings can change this.
  case denied
  /// A profile, parental control or the global Location Services switch forbids it.
  case restricted
  /// The prompt was not answered (it was cancelled).
  case undetermined
}

/// One position, as the system reported it.
struct LocationFix: Hashable, Sendable {
  let latitude: Double
  let longitude: Double
}

enum LocationError: Error, Hashable, Sendable {
  case denied
  case unavailable
  case timedOut
}

/// Where a position comes from: CoreLocation in the app, a fake in tests.
///
/// Creating the provider touches nothing. The system manager is created inside
/// `requestAuthorization()` or `requestFix()` and released when they finish or are cancelled, so
/// an idle plugin holds no location resource.
@MainActor
protocol LocationProvider: AnyObject {
  /// Shows the system prompt if the user was never asked, and returns the answer. Call it only
  /// through `PluginContext.requestAccess(to:using:)`, after the user pressed a button.
  func requestAuthorization() async -> LocationAuthorization

  /// One fix, at kilometer accuracy. Call it only after `requestAuthorization()` answered
  /// `.authorized`.
  func requestFix() async throws -> LocationFix

  /// Abandons a pending prompt or fix and releases the manager. Whatever awaits it returns or
  /// throws promptly, exactly once, and nothing arrives afterwards. Idempotent.
  func cancel()
}
