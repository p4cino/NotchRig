import Foundation
import NotchPluginSDK
import Observation

/// State and transient overlay coordinator for system volume, display brightness and keyboard light.
@Observable
@MainActor
final class SystemHUDModel {
  static let preferencesKey = "preferences"
  static let activityKey = "overlay"
  static let stepSize: Double = 1.0 / 16.0
  static let changeEpsilon: Double = 0.0005

  private(set) var channels: [SystemHUDChannel: ChannelState]
  private(set) var activeOverlay: ActiveOverlay?
  var preferences: SystemHUDPreferences {
    didSet {
      guard preferences != oldValue else { return }
      savePreferences()
      if let overlay = activeOverlay, !preferences.isHUDEnabled(for: overlay.channel) {
        dismissOverlay()
      }
    }
  }

  @ObservationIgnored private let context: PluginContext
  @ObservationIgnored private let provider: any SystemHUDProvider
  @ObservationIgnored private let time: SystemHUDTimeSource
  @ObservationIgnored private var dismissTask: Task<Void, Never>?
  @ObservationIgnored private var overlayExpiresAt: Date?
  /// The value the overlay last published, so a continuous slider drag does not republish.
  @ObservationIgnored private var publishedOverlayState: ChannelState?
  @ObservationIgnored private var activeOverlayChannel: SystemHUDChannel?
  @ObservationIgnored private var isStopped = false

  init(
    context: PluginContext,
    provider: any SystemHUDProvider,
    time: SystemHUDTimeSource
  ) {
    self.context = context
    self.provider = provider
    self.time = time
    preferences = context.preference(forKey: Self.preferencesKey) ?? SystemHUDPreferences()

    let initial = provider.readAll()
    var sanitized: [SystemHUDChannel: ChannelState] = [:]
    for channel in SystemHUDChannel.allCases {
      if let reading = initial[channel] {
        sanitized[channel] = ChannelState(
          level: reading.level,
          isMuted: reading.isMuted,
          isAvailable: reading.isAvailable,
          isWritable: reading.isWritable
        )
      } else {
        sanitized[channel] = .unavailable()
      }
    }
    channels = sanitized

    provider.startObserving { [weak self] reading in
      self?.handleReading(reading)
    }
    refreshCommands()
  }

  func state(for channel: SystemHUDChannel) -> ChannelState {
    channels[channel] ?? .unavailable()
  }

  func handleReading(_ reading: SystemHUDReading) {
    guard !isStopped else { return }
    let newState = ChannelState(
      level: reading.level,
      isMuted: reading.isMuted,
      isAvailable: reading.isAvailable,
      isWritable: reading.isWritable
    )
    let oldState = state(for: reading.channel)
    channels[reading.channel] = newState

    let levelChanged = abs(oldState.level - newState.level) >= Self.changeEpsilon
    let muteChanged = oldState.isMuted != newState.isMuted
    if muteChanged || oldState.isWritable != newState.isWritable
      || oldState.isAvailable != newState.isAvailable
    {
      refreshCommands()
    }
    if !newState.isAvailable {
      if activeOverlay?.channel == reading.channel {
        dismissOverlay()
      }
      return
    }
    if (levelChanged || muteChanged) && preferences.isHUDEnabled(for: reading.channel) {
      presentOverlay(for: reading.channel, state: newState)
    }
  }

  func setLevel(_ level: Double, for channel: SystemHUDChannel) {
    guard !isStopped else { return }
    let clamped = ChannelState.clamp(level)
    let oldState = state(for: channel)
    guard provider.setLevel(clamped, for: channel) else { return }
    var updated = oldState
    updated.level = clamped
    channels[channel] = updated
    if preferences.isHUDEnabled(for: channel) {
      presentOverlay(for: channel, state: updated)
    }
    if oldState.isMuted != updated.isMuted || oldState.isWritable != updated.isWritable
      || oldState.isAvailable != updated.isAvailable
    {
      refreshCommands()
    }
  }

  func step(_ delta: Double, for channel: SystemHUDChannel) {
    guard !isStopped, delta.isFinite, delta != 0 else { return }
    var current = state(for: channel)
    var didUnmute = false
    if channel == .volume && current.isMuted && delta > 0 {
      if provider.setMuted(false, for: .volume) {
        current.isMuted = false
        channels[.volume] = current
        didUnmute = true
      }
    }
    let target = ChannelState.clamp(current.level + delta)
    setLevel(target, for: channel)
    if didUnmute {
      if preferences.isHUDEnabled(for: .volume),
        activeOverlay?.channel != .volume
          || activeOverlay?.isMuted != false
      {
        presentOverlay(for: .volume, state: current)
      }
      refreshCommands()
    }
  }

  func toggleMute() {
    guard !isStopped else { return }
    var current = state(for: .volume)
    let newMuted = !current.isMuted
    guard provider.setMuted(newMuted, for: .volume) else { return }
    current.isMuted = newMuted
    channels[.volume] = current
    if preferences.isHUDEnabled(for: .volume) {
      presentOverlay(for: .volume, state: current)
    }
    refreshCommands()
  }

  func presentOverlay(for channel: SystemHUDChannel, state: ChannelState) {
    let now = time.now()
    let expiresAt = now.addingTimeInterval(preferences.autoHideSeconds)
    activeOverlay = ActiveOverlay(
      channel: channel,
      level: state.level,
      isMuted: state.isMuted,
      updatedAt: now
    )
    overlayExpiresAt = expiresAt
    // Dragging a slider moves the level continuously, so this runs dozens of times per second.
    // Publish only when the value the overlay shows actually changes; the host contract forbids
    // publishing once per frame, and a repeated identical activity is a wasted notch re-render.
    let shown = ChannelState(
      level: state.level, isMuted: state.isMuted, isAvailable: state.isAvailable,
      isWritable: state.isWritable)
    if shown != publishedOverlayState || activeOverlayChannel != channel {
      publishedOverlayState = shown
      activeOverlayChannel = channel
      context.publish(
        LiveActivity(
          key: Self.activityKey,
          title: channel.title,
          systemImage: state.systemImage(for: channel),
          content: state.isMuted ? .text(L10n.string("Muted")) : .progress(state.effectiveLevel),
          priority: .timeSensitive,
          relevantContexts: [.media, .focus, .development]
        )
      )
    }

    dismissTask?.cancel()
    dismissTask = context.run { [weak self, time] in
      // Loops because the system clock may be set back while waiting.
      while !Task.isCancelled, let remaining = self?.overlayRemaining, remaining > 0 {
        do {
          try await time.sleep(remaining)
        } catch {
          return
        }
      }
      guard !Task.isCancelled else { return }
      self?.dismissOverlay()
    }
  }

  func dismissOverlay() {
    dismissTask?.cancel()
    dismissTask = nil
    overlayExpiresAt = nil
    activeOverlay = nil
    publishedOverlayState = nil
    activeOverlayChannel = nil
    context.endActivity(key: Self.activityKey)
  }

  func stop() {
    isStopped = true
    dismissTask?.cancel()
    dismissTask = nil
    provider.stopObserving()
    activeOverlay = nil
    overlayExpiresAt = nil
    context.endActivity(key: Self.activityKey)
  }

  // MARK: Private helpers

  private var overlayRemaining: TimeInterval? {
    overlayExpiresAt.map { $0.timeIntervalSince(time.now()) }
  }

  private func savePreferences() {
    do {
      try context.setPreference(preferences, forKey: Self.preferencesKey)
    } catch PluginContextError.inactive {
      // A settings view can outlive the plugin by one update; its last write is obsolete.
    } catch {
      assertionFailure("SystemHUDPreferences must always be encodable: \(error)")
    }
  }

  private func refreshCommands() {
    let volumeMuted = state(for: .volume).isMuted
    var commands = [
      command(
        "hud.volume.up", L10n.string("Volume Up"), ["audio", "louder", "sound"], "speaker.wave.3"
      ) {
        $0.step(Self.stepSize, for: .volume)
      },
      command(
        "hud.volume.down", L10n.string("Volume Down"), ["audio", "quieter", "sound"],
        "speaker.wave.1"
      ) {
        $0.step(-Self.stepSize, for: .volume)
      },
      command(
        "hud.volume.mute",
        volumeMuted ? L10n.string("Unmute Volume") : L10n.string("Mute Volume"),
        ["audio", "silence", "sound"],
        volumeMuted ? "speaker.wave.2" : "speaker.slash"
      ) { $0.toggleMute() },
    ]
    if state(for: .displayBrightness).isWritable {
      commands.append(
        command(
          "hud.brightness.up", L10n.string("Brightness Up"), ["display", "screen"], "sun.max"
        ) {
          $0.step(Self.stepSize, for: .displayBrightness)
        })
      commands.append(
        command(
          "hud.brightness.down", L10n.string("Brightness Down"), ["display", "screen"], "sun.min"
        ) {
          $0.step(-Self.stepSize, for: .displayBrightness)
        })
    }
    if state(for: .keyboardBacklight).isWritable {
      commands.append(
        command(
          "hud.keyboard.up", L10n.string("Keyboard Backlight Up"), ["keyboard", "light"],
          "light.max"
        ) {
          $0.step(Self.stepSize, for: .keyboardBacklight)
        })
      commands.append(
        command(
          "hud.keyboard.down", L10n.string("Keyboard Backlight Down"), ["keyboard", "light"],
          "light.min"
        ) {
          $0.step(-Self.stepSize, for: .keyboardBacklight)
        })
    }
    context.setCommands(commands)
  }

  private func command(
    _ key: String,
    _ title: String,
    _ keywords: [String],
    _ systemImage: String,
    action: @escaping @MainActor @Sendable (SystemHUDModel) -> Void
  ) -> PluginCommand {
    PluginCommand(key: key, title: title, keywords: keywords, systemImage: systemImage) {
      [weak self] in
      self.map(action)
    }
  }
}
