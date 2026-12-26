import Foundation

enum CameraAccess: Hashable, Sendable {
  /// macOS will show a prompt when asked.
  case undetermined
  /// Only the user can change this, in System Settings. Includes "restricted".
  case denied
  case granted
}

enum CameraFailure: Error, Hashable, Sendable {
  /// No camera is connected, or it vanished.
  case noCamera
  /// The session could not be configured or started.
  case cannotStart
  /// Another app took the camera, or the system revoked it.
  case interrupted
}

/// One capture session. It is created idle, runs at most once and never restarts.
@MainActor
protocol CameraSession: AnyObject {
  /// Starts capture and returns once frames flow. Throws `CameraFailure`.
  ///
  /// `onFailure` reports a later interruption or runtime error. It is never called after `stop()`.
  func start(onFailure: @escaping @MainActor (CameraFailure) -> Void) async throws

  /// Stops capture, removes every observer and turns the camera off. Synchronous, idempotent, and
  /// safe to call while `start` is still running, in which case that `start` throws
  /// `CancellationError` (or returns) without leaving the camera on.
  func stop()
}

/// Where cameras come from: AVFoundation in the app, a mock in tests.
@MainActor
protocol CameraSource: AnyObject {
  /// Current authorization. Reading it never prompts.
  var access: CameraAccess { get }

  /// Shows the macOS prompt. Call it only through `PluginContext.requestAccess(to:using:)`.
  func requestAccess() async throws -> Bool

  /// Creates an idle session. Creating one never touches the camera.
  func makeSession() -> any CameraSession
}
