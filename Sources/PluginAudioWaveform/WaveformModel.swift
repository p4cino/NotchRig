import Foundation
import NotchPluginSDK
import Observation
import PluginMediaCore

/// Decides when the process tap exists and turns what it delivers into bar levels.
///
/// Nothing runs until the user presses Connect: `begin()` only reads the saved choice and watches
/// the media coordinator. While connected, the tap exists only when `CaptureGate` says so
/// (the view is visible and a player is playing or none is known), and the frame loop exists only
/// while the tap does. Without consent the view shows a static placeholder; a level is never made
/// up.
@Observable
@MainActor
final class WaveformModel {
  enum Phase: Equatable {
    /// The user has not pressed Connect.
    case notConnected
    /// The Connect prompt is open.
    case connecting
    /// Connected, but the view is not on screen.
    case hidden
    /// Connected and visible, but every known player is paused.
    case paused
    /// The tap is running and `levels` are real.
    case capturing
    case failed(ProcessTapError)
  }

  /// Frames per second of the expanded waveform loop.
  static let framesPerSecond = 30
  static let frameInterval = 1 / TimeInterval(framesPerSecond)
  /// Frames per second when only the compact `.live` visualizer is visible.
  static let compactFramesPerSecond = 20
  static let compactFrameInterval = 1 / TimeInterval(compactFramesPerSecond)
  /// Live Activity and audio channel key for the optional compact visualizer.
  static let compactVisualizerActivityKey = "compact-visualizer"
  static let compactVisualizerChannelKey = "compact-visualizer"
  static let compactVisualizerBarCount = AudioVisualizerSpec.defaultBarCount
  /// How long playback may stop before the tap is torn down, so track changes cost nothing.
  static let pauseGrace: TimeInterval = 1.5
  /// Quiet period after the last output change before the tap is rebuilt.
  static let routeSettleTime: TimeInterval = 0.25
  /// How long a playing player may deliver nothing but zeros before the view says so.
  static let silenceHintDelay: TimeInterval = 3
  static let privacySettings = URL(
    string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture")

  private(set) var phase = Phase.notConnected
  private(set) var levels = LevelMeter().levels
  /// True after a few seconds in which a playing player delivered only zeros.
  private(set) var showsSilenceHint = false
  private(set) var isConnected = false
  /// Opt-in mode for the compact notch visualizer. Defaults to `.off`.
  private(set) var compactVisualizerMode: CompactVisualizerMode = .off
  /// Set when Connect could not build the capture pipeline at all.
  private(set) var connectFailed = false

  @ObservationIgnored private let context: PluginContext
  @ObservationIgnored private let media: MediaCoordinator
  @ObservationIgnored private let services: WaveformServices
  @ObservationIgnored private let clock: MediaClock
  @ObservationIgnored private var playback: PlaybackObservation?
  @ObservationIgnored private var isPlaying: [Bool] = []
  @ObservationIgnored private var isExpandedVisible = false
  @ObservationIgnored private var isCompactVisible = false
  @ObservationIgnored private var isStopped = false
  @ObservationIgnored private var isConnecting = false
  @ObservationIgnored private var compactSink: AudioLevelSink?
  @ObservationIgnored private var publishedCompactSpec: AudioVisualizerSpec?
  @ObservationIgnored private var activeLoopInterval: TimeInterval?

  @ObservationIgnored private var session: ProcessTapSession?
  @ObservationIgnored private var reader: SampleRingReader?
  @ObservationIgnored private var meter = LevelMeter()
  @ObservationIgnored private var scratch: [Float] = []
  @ObservationIgnored private var silentTicks = 0
  @ObservationIgnored private var failure: ProcessTapError?
  /// Set when the output changed while the tap was kept alive only by the pause grace period.
  @ObservationIgnored private var routeChangedWhileSuspended = false
  /// Present exactly while the gate wants capture, or for the grace period after it stopped
  /// wanting it.
  @ObservationIgnored private var routeObservation: (any CaptureObservation)?

  @ObservationIgnored private var loopTask: Task<Void, Never>?
  @ObservationIgnored private var graceTask: Task<Void, Never>?
  @ObservationIgnored private var restartTask: Task<Void, Never>?
  @ObservationIgnored private var connectTask: Task<Void, Never>?

  init(
    context: PluginContext, media: MediaCoordinator, services: WaveformServices,
    clock: MediaClock
  ) {
    self.context = context
    self.media = media
    self.services = services
    self.clock = clock
  }

  /// Reads the saved choice and starts watching playback. Creates no tap, listener, task or
  /// prompt.
  func begin() {
    let saved = context.preference(WaveformPreferences.self, forKey: WaveformPreferences.key)
    // A choice made in another build may no longer be backed by a grant: ask again instead of
    // letting a capture start raise the system prompt without a Connect press.
    isConnected = saved?.isConnected == true && saved?.connectedBuild == services.buildIdentity
    compactVisualizerMode = saved?.compactVisualizerMode ?? .off
    playback = PlaybackObservation(media: media) { [weak self] isPlaying in
      self?.playbackChanged(isPlaying)
    }
    reconcileCompactVisualizer()
    reconcile()
  }

  // MARK: Gate

  var gate: CaptureGate {
    CaptureGate(
      isConnected: isConnected,
      isExpandedVisible: isExpandedVisible,
      isCompactVisible: isCompactVisible,
      isStopped: isStopped,
      playbackAllows: CaptureGate.playbackAllows(isPlaying))
  }

  /// True while a tap exists. Exposed for tests and for the settings view.
  var hasSession: Bool { session != nil }

  func setVisible(_ isVisible: Bool) {
    guard !isStopped, isExpandedVisible != isVisible else { return }
    isExpandedVisible = isVisible
    reconcile()
  }

  func setCompactVisible(_ isVisible: Bool) {
    guard !isStopped, isCompactVisible != isVisible else { return }
    isCompactVisible = isVisible
    if !isVisible {
      compactSink?.clear()
    }
    reconcile()
  }

  func setCompactVisualizerMode(_ mode: CompactVisualizerMode) {
    guard !isStopped, compactVisualizerMode != mode else { return }
    compactVisualizerMode = mode
    savePreferences()
    reconcileCompactVisualizer()
    reconcile()
  }

  private func playbackChanged(_ isPlaying: [Bool]) {
    guard !isStopped else { return }
    self.isPlaying = isPlaying
    reconcileCompactVisualizer()
    reconcile()
  }

  private func reconcileCompactVisualizer() {
    guard !isStopped else { return }
    let isAnyPlayerPlaying = isPlaying.contains(true)
    let desiredSpec: AudioVisualizerSpec?

    switch compactVisualizerMode {
    case .off:
      unregisterCompactChannel()
      desiredSpec = nil
    case .decorative:
      unregisterCompactChannel()
      desiredSpec =
        isAnyPlayerPlaying
        ? AudioVisualizerSpec(source: .decorative, barCount: Self.compactVisualizerBarCount)
        : nil
    case .live:
      if isConnected {
        registerCompactChannelIfNeeded()
        desiredSpec =
          isAnyPlayerPlaying
          ? AudioVisualizerSpec(
            source: .live(channelKey: Self.compactVisualizerChannelKey),
            barCount: Self.compactVisualizerBarCount
          )
          : nil
      } else {
        unregisterCompactChannel()
        desiredSpec = nil
      }
    }

    guard desiredSpec != publishedCompactSpec else { return }
    if let desiredSpec {
      let title =
        switch desiredSpec.source {
        case .decorative: L10n.string("Decorative Visualizer")
        case .live: L10n.string("Audio Visualizer")
        }
      context.publish(
        LiveActivity(
          key: Self.compactVisualizerActivityKey,
          title: title,
          systemImage: "waveform",
          content: .audioVisualizer(desiredSpec),
          priority: .ambient,
          relevantContexts: []
        )
      )
      publishedCompactSpec = desiredSpec
    } else if publishedCompactSpec != nil {
      context.endActivity(key: Self.compactVisualizerActivityKey)
      publishedCompactSpec = nil
    }
  }

  private func registerCompactChannelIfNeeded() {
    guard compactSink == nil else { return }
    compactSink = context.registerAudioLevelChannel(key: Self.compactVisualizerChannelKey) {
      [weak self] isVisible in
      self?.setCompactVisible(isVisible)
    }
  }

  private func unregisterCompactChannel() {
    guard compactSink != nil else { return }
    compactSink?.clear()
    compactSink = nil
    isCompactVisible = false
    context.unregisterAudioLevelChannel(key: Self.compactVisualizerChannelKey)
  }

  private var activeFrameInterval: TimeInterval {
    isExpandedVisible ? Self.frameInterval : Self.compactFrameInterval
  }

  /// Brings the tap, the route observer and the grace timer in line with `gate`.
  private func reconcile() {
    guard !isStopped else { return }
    let gate = gate
    if gate.shouldCapture {
      graceTask?.cancel()
      graceTask = nil
      if routeObservation == nil {
        startCapture()
      } else if routeChangedWhileSuspended {
        // The output moved while playback was paused inside the grace period, so the old tap is
        // pinned to a device that is no longer the default.
        routeChangedWhileSuspended = false
        closeSession()
        openSession()
      } else if session != nil, activeLoopInterval != activeFrameInterval {
        startLoop()
      }
    } else if routeObservation != nil {
      if gate.isConnected && (gate.isExpandedVisible || gate.isCompactVisible)
        && !gate.playbackAllows
      {
        beginGrace()
      } else {
        stopCapture()
      }
    }
    refresh()
  }

  // MARK: Capture

  private func startCapture() {
    routeObservation = services.routes.observe { [weak self] in
      self?.outputRouteChanged()
    }
    openSession()
  }

  /// Tears everything down at once: timers and loop first, then the route observer, then the
  /// tap itself (stopIO, destroy aggregate device, destroy tap).
  private func stopCapture() {
    routeChangedWhileSuspended = false
    graceTask?.cancel()
    graceTask = nil
    restartTask?.cancel()
    restartTask = nil
    loopTask?.cancel()
    loopTask = nil
    routeObservation?.cancel()
    routeObservation = nil
    closeSession()
    failure = nil
  }

  private func openSession() {
    let ring = SampleRing()
    let session = ProcessTapSession(backend: services.makeBackend(), ring: ring)
    do {
      try session.start()
    } catch {
      failure = error
      return
    }
    failure = nil
    self.session = session
    reader = SampleRingReader(ring: ring)
    meter.reset()
    levels = meter.levels
    silentTicks = 0
    showsSilenceHint = false
    startLoop()
  }

  private func closeSession() {
    loopTask?.cancel()
    loopTask = nil
    activeLoopInterval = nil
    session?.stop()
    session = nil
    reader = nil
    meter.reset()
    levels = meter.levels
    compactSink?.clear()
    silentTicks = 0
    showsSilenceHint = false
  }

  // MARK: Grace

  /// Playback stopped: keep the tap for a moment, because a track change looks the same.
  private func beginGrace() {
    guard graceTask == nil else { return }
    let clock = clock
    graceTask = context.run { [weak self] in
      do {
        try await clock.sleep(Self.pauseGrace)
      } catch {
        return
      }
      guard !Task.isCancelled, let self, !isStopped else { return }
      graceTask = nil
      if !gate.shouldCapture {
        stopCapture()
        refresh()
      }
    }
  }

  // MARK: Output route

  private func outputRouteChanged() {
    guard !isStopped, routeObservation != nil else { return }
    restartTask?.cancel()
    let clock = clock
    restartTask = context.run { [weak self] in
      do {
        try await clock.sleep(Self.routeSettleTime)
      } catch {
        return
      }
      guard !Task.isCancelled, let self, !isStopped else { return }
      restartTask = nil
      guard gate.shouldCapture else {
        routeChangedWhileSuspended = true
        return
      }
      closeSession()
      openSession()
      refresh()
    }
  }

  // MARK: Frame loop

  private func startLoop() {
    loopTask?.cancel()
    let interval = activeFrameInterval
    activeLoopInterval = interval
    let clock = clock
    loopTask = context.run { [weak self] in
      while !Task.isCancelled {
        do {
          try await clock.sleep(interval)
        } catch {
          return
        }
        guard
          !Task.isCancelled,
          let self,
          !isStopped,
          session != nil,
          isExpandedVisible || isCompactVisible
        else { return }
        tick(deltaTime: interval)
      }
    }
  }

  private func tick(deltaTime: TimeInterval) {
    guard reader != nil else { return }
    reader?.read(into: &scratch)
    meter.push(scratch, deltaTime: deltaTime)
    levels = meter.levels
    if let compactSink, isCompactVisible {
      let count = min(Self.compactVisualizerBarCount, meter.levels.count)
      let offset = meter.levels.count - count
      for index in 0..<count {
        compactSink.store(bar: index, level: meter.levels[offset + index])
      }
    }
    if scratch.contains(where: { $0 != 0 }) {
      silentTicks = 0
    } else {
      silentTicks += 1
    }
    updateSilenceHint()
  }

  private func updateSilenceHint() {
    let needed = Int((Self.silenceHintDelay * TimeInterval(Self.framesPerSecond)).rounded(.up))
    let shows = silentTicks >= needed && isPlaying.contains(true) && session != nil
    if shows != showsSilenceHint {
      showsSilenceHint = shows
    }
  }

  // MARK: Connect

  /// The Connect button: the only place that shows the System Audio Recording prompt.
  func connect() {
    guard !isStopped, !isConnecting, !isConnected else { return }
    isConnecting = true
    connectFailed = false
    refresh()
    let access = services.access
    connectTask = context.run { [weak self] in
      var isReady = false
      var isDismissed = false
      do {
        isReady =
          try await self?.context.requestAccess(to: .audioCapture) {
            await access.promptForAccess()
          } ?? false
      } catch {
        // The plugin was disabled while the prompt was open: nothing is saved or started.
        isDismissed = true
      }
      guard let self, !isStopped else { return }
      isConnecting = false
      connectTask = nil
      if isDismissed {
        refresh()
      } else if isReady {
        setConnected(true)
      } else {
        connectFailed = true
        refresh()
      }
    }
  }

  func disconnect() {
    guard !isStopped else { return }
    setConnected(false)
  }

  private func setConnected(_ isConnected: Bool) {
    self.isConnected = isConnected
    connectFailed = false
    savePreferences()
    reconcileCompactVisualizer()
    reconcile()
  }

  private func savePreferences() {
    let preferences = WaveformPreferences(
      isConnected: isConnected,
      connectedBuild: isConnected ? services.buildIdentity : nil,
      compactVisualizerMode: compactVisualizerMode
    )
    do {
      try context.setPreference(preferences, forKey: WaveformPreferences.key)
    } catch PluginContextError.inactive {
      // Disabled meanwhile: the choice is obsolete.
    } catch {
      assertionFailure("WaveformPreferences must always be encodable: \(error)")
    }
  }

  func openPrivacySettings() {
    guard !isStopped, let url = Self.privacySettings else { return }
    services.open(url)
  }

  // MARK: State

  private func refresh() {
    let next: Phase
    if !isConnected {
      next = isConnecting ? .connecting : .notConnected
    } else if session != nil {
      next = .capturing
    } else if let failure, routeObservation != nil {
      next = .failed(failure)
    } else if !isExpandedVisible && !isCompactVisible {
      next = .hidden
    } else {
      next = .paused
    }
    if next != phase {
      phase = next
    }
    updateSilenceHint()
  }

  // MARK: Shutdown

  /// Synchronous and idempotent: nothing arrives after it returns.
  func shutDown() {
    guard !isStopped else { return }
    isStopped = true
    playback?.stop()
    playback = nil
    loopTask?.cancel()
    graceTask?.cancel()
    restartTask?.cancel()
    connectTask?.cancel()
    loopTask = nil
    graceTask = nil
    restartTask = nil
    connectTask = nil
    activeLoopInterval = nil
    routeObservation?.cancel()
    routeObservation = nil
    session?.stop()
    session = nil
    reader = nil
    compactSink?.clear()
    compactSink = nil
    isCompactVisible = false
    isExpandedVisible = false
    if publishedCompactSpec != nil {
      context.endActivity(key: Self.compactVisualizerActivityKey)
      publishedCompactSpec = nil
    }
    context.unregisterAudioLevelChannel(key: Self.compactVisualizerChannelKey)
  }
}
