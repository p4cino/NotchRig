import Foundation
import NotchPluginSDK
import Observation

/// Mirrors the default microphone's mute state into one command and one Live Activity.
///
/// Nothing polls and no task runs: CoreAudio calls back on every change, so the model only reacts.
@Observable
@MainActor
final class MicMuteModel {
  static let commandKey = "toggle"
  static let activityKey = "muted"

  private(set) var state: MicrophoneState
  private(set) var lastError: MicrophoneError?

  @ObservationIgnored private let context: PluginContext
  @ObservationIgnored private let control: any MicrophoneControl
  @ObservationIgnored private var observation: (any MicrophoneObservation)?
  /// Set once by `shutDown()`. Late calls check it, so a stopped model cannot change anything.
  @ObservationIgnored private var isShutDown = false

  init(context: PluginContext, control: any MicrophoneControl) {
    self.context = context
    self.control = control
    state = control.state
    observation = control.observe { [weak self] in self?.refresh() }
    // A change between the first read and the subscription would otherwise go unnoticed.
    state = control.state
    publish()
  }

  // MARK: Actions

  func toggle() {
    switch state {
    case .live: setMuted(true)
    case .muted: setMuted(false)
    case .unavailable: break
    }
  }

  func setMuted(_ isMuted: Bool) {
    guard !isShutDown, state != .unavailable else { return }
    do {
      try control.setMuted(isMuted)
      lastError = nil
    } catch {
      lastError = (error as? MicrophoneError) ?? .unavailable
    }
    // The device is the source of truth, so the state is read back even after a failure.
    refresh()
  }

  /// Re-reads the device. Called by the observation and after every `setMuted`.
  func refresh() {
    guard !isShutDown else { return }
    let current = control.state
    guard current != state else { return }
    state = current
    publish()
  }

  func shutDown() {
    guard !isShutDown else { return }
    isShutDown = true
    observation?.cancel()
    observation = nil
    context.endActivity(key: Self.activityKey)
  }

  // MARK: Publishing

  private func publish() {
    context.setCommands(commands)
    if state == .muted {
      context.publish(mutedActivity)
    } else {
      context.endActivity(key: Self.activityKey)
    }
  }

  /// Offers the toggle only while there is a device to toggle.
  private var commands: [PluginCommand] {
    guard state != .unavailable else { return [] }
    let isMuted = state == .muted
    return [
      PluginCommand(
        key: Self.commandKey,
        title: isMuted ? "Unmute Microphone" : "Mute Microphone",
        keywords: ["mic", "microphone", "mute", "unmute", "call"],
        systemImage: isMuted ? "mic" : "mic.slash"
      ) { [weak self] in
        self?.toggle()
      }
    ]
  }

  /// Shown only while muted. Meetings are where a muted microphone is most often forgotten.
  private var mutedActivity: LiveActivity {
    LiveActivity(
      key: Self.activityKey,
      title: "Microphone Muted",
      systemImage: "mic.slash.fill",
      content: .text("Muted"),
      priority: .standard,
      relevantContexts: [.meeting],
      action: LiveActivity.Action(title: "Unmute", commandKey: Self.commandKey)
    )
  }
}
