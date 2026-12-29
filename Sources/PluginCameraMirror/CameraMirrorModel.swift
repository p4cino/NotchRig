import Foundation
import NotchPluginSDK
import Observation

/// Runs the preview the user asked for. The camera is on only while `phase` is `.running`, or
/// on its way there, and that requires the user's explicit press of a button in a visible view.
///
/// Every asynchronous step (a permission prompt, a session start) carries the `generation` it
/// began in. Stopping changes the generation, so a step that finishes later cannot turn the
/// camera on.
@Observable
@MainActor
final class CameraMirrorModel {
  enum Phase: Hashable {
    case idle
    case requestingAccess
    case starting
    case running
    case failed(CameraFailure)
  }

  private static let privacySettings = URL(
    string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera")
  private static let stopKey = "stop"
  private static let keywords = ["camera", "mirror", "webcam", "call", "preview"]

  /// Starts as `.undetermined` and is read by `checkAccess()`, so creating the model never reads
  /// the camera's authorization.
  private(set) var access: CameraAccess = .undetermined
  private(set) var phase: Phase = .idle {
    didSet {
      if phase != oldValue {
        refreshCommands()
      }
    }
  }
  /// The session of the current preview. `nil` whenever the camera is off.
  private(set) var session: (any CameraSession)?

  @ObservationIgnored private let context: PluginContext
  @ObservationIgnored private let source: any CameraSource
  @ObservationIgnored private let open: @MainActor @Sendable (URL) -> Void
  @ObservationIgnored private var task: Task<Void, Never>?
  @ObservationIgnored private var generation = 0
  @ObservationIgnored private var isShutDown = false

  init(
    context: PluginContext,
    source: any CameraSource,
    open: @escaping @MainActor @Sendable (URL) -> Void
  ) {
    self.context = context
    self.source = source
    self.open = open
  }

  /// True while the camera is on or being switched on.
  var isActive: Bool {
    switch phase {
    case .requestingAccess, .starting, .running: true
    case .idle, .failed: false
    }
  }

  // MARK: Preview

  /// The Start button. Prompts only when access is undetermined, and sends the user to System
  /// Settings when access is denied.
  func showPreview() {
    guard !isShutDown else { return }
    switch phase {
    case .requestingAccess, .starting, .running:
      return
    case .idle, .failed:
      break
    }
    checkAccess()
    switch access {
    case .granted:
      startSession()
    case .undetermined:
      requestAccessThenStart()
    case .denied:
      // macOS does not show the prompt again once refused, so send the user to Settings.
      if let url = Self.privacySettings {
        open(url)
      }
      phase = .idle
    }
  }

  func stopPreview() {
    generation += 1
    task?.cancel()
    task = nil
    session?.stop()
    session = nil
    phase = .idle
  }

  /// The preview is on screen only while its view is. Leaving the view turns the camera off.
  func viewDidDisappear() {
    stopPreview()
  }

  /// The plugin is being disabled. Nothing starts afterwards.
  func shutDown() {
    isShutDown = true
    stopPreview()
  }

  /// Picks up a change made in System Settings, which macOS does not announce.
  func checkAccess() {
    let current = source.access
    if current != access {
      access = current
    }
  }

  // MARK: Steps

  private func requestAccessThenStart() {
    generation += 1
    let token = generation
    phase = .requestingAccess
    task = context.run { [weak self, context, source] in
      // A refusal or a failed prompt shows up in `source.access`, which decides the next step.
      _ = try? await context.requestAccess(to: .camera) {
        try await source.requestAccess()
      }
      guard let self, self.generation == token else { return }
      self.access = source.access
      if self.access == .granted {
        self.startSession()
      } else {
        self.phase = .idle
      }
    }
  }

  private func startSession() {
    generation += 1
    let token = generation
    let session = source.makeSession()
    self.session = session
    phase = .starting
    task = context.run { [weak self] in
      let failure: CameraFailure?
      do {
        try await session.start { [weak self] in
          self?.reportFailure($0, token: token)
        }
        failure = nil
      } catch {
        failure = (error as? CameraFailure) ?? .cannotStart
      }
      guard let self else {
        session.stop()
        return
      }
      self.finishStart(of: session, token: token, failure: failure)
    }
  }

  private func finishStart(of session: any CameraSession, token: Int, failure: CameraFailure?) {
    guard token == generation else {
      // Stopped while starting. The camera may have come on after the stop, so stop again;
      // stopping is idempotent.
      session.stop()
      return
    }
    if let failure {
      stopPreview()
      phase = .failed(failure)
    } else {
      phase = .running
    }
  }

  /// Reports an interruption or runtime error. A report from a stopped or older session is
  /// ignored.
  private func reportFailure(_ failure: CameraFailure, token: Int) {
    guard token == generation else { return }
    stopPreview()
    phase = .failed(failure)
  }

  // MARK: Commands

  /// Only "stop" is offered. Starting from the palette would turn the camera on without a view
  /// that shows the user what is being captured.
  private func refreshCommands() {
    guard isActive else {
      context.setCommands([])
      return
    }
    context.setCommands([
      PluginCommand(
        key: Self.stopKey,
        title: L10n.string("Stop Camera Mirror"),
        keywords: Self.keywords,
        systemImage: "camera"
      ) { [weak self] in
        self?.stopPreview()
      }
    ])
  }
}
