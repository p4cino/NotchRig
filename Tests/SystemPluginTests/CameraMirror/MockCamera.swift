import Foundation

@testable import PluginCameraMirror

/// Camera controlled by a test. It records everything the plugin asks of it.
@MainActor
final class MockCameraSource: CameraSource {
  var access: CameraAccess {
    accessReads += 1
    return storedAccess
  }
  var storedAccess: CameraAccess
  var answersPrompt: @MainActor () async throws -> Bool = { true }
  /// Applied to the sessions made from now on.
  var startFailure: CameraFailure?
  /// Applied to the sessions made from now on: their `start` waits until `releaseStart()`.
  var holdsStart = false

  private(set) var accessReads = 0
  private(set) var prompts = 0
  private(set) var sessions: [MockCameraSession] = []

  init(access: CameraAccess) {
    storedAccess = access
  }

  func requestAccess() async throws -> Bool {
    prompts += 1
    let isGranted = try await answersPrompt()
    storedAccess = isGranted ? .granted : .denied
    return isGranted
  }

  func makeSession() -> any CameraSession {
    let session = MockCameraSession(failure: startFailure, holdsStart: holdsStart)
    sessions.append(session)
    return session
  }
}

/// Stands in for one capture session. `isCameraOn` is the green LED.
@MainActor
final class MockCameraSession: CameraSession {
  private let failure: CameraFailure?
  private let holdsStart: Bool
  private var gate: CheckedContinuation<Void, Never>?
  private var onFailure: (@MainActor (CameraFailure) -> Void)?

  private(set) var startCount = 0
  private(set) var stopCount = 0
  private(set) var isCameraOn = false
  /// Failures the test fired after `stop()`. The model must ignore them.
  private(set) var failuresAfterStop = 0

  init(failure: CameraFailure?, holdsStart: Bool) {
    self.failure = failure
    self.holdsStart = holdsStart
  }

  func start(onFailure: @escaping @MainActor (CameraFailure) -> Void) async throws {
    startCount += 1
    self.onFailure = onFailure
    if let failure {
      throw failure
    }
    if holdsStart {
      await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        gate = continuation
      }
    }
    // Like the real session, a stop that came first leaves nothing running.
    if stopCount > 0 {
      throw CancellationError()
    }
    isCameraOn = true
  }

  /// Lets a held `start` continue.
  func releaseStart() {
    gate?.resume()
    gate = nil
  }

  func stop() {
    stopCount += 1
    isCameraOn = false
  }

  /// Reports a failure as the hardware would. The callback stays set after `stop()`, so the
  /// model's own guard is what is tested.
  func fireFailure(_ failure: CameraFailure) {
    if stopCount > 0 {
      failuresAfterStop += 1
    }
    onFailure?(failure)
  }
}
