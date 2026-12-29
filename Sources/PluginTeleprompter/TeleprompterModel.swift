import Foundation
import NotchPluginSDK
import Observation

/// The teleprompter's state: preferences, the script, and playback, which is the pure
/// `TeleprompterPlayback` fed with the clock.
///
/// **What runs.** Nothing, except while the script scrolls: then there is one task, sleeping until
/// the end of the script (`endTask`). Rendering is the views' job: they sample `offset()` once per
/// frame inside a `TimelineView` that is paused whenever `isRunning` is false. So a paused,
/// hovered, collapsed or stopped teleprompter has no task and no frame callback.
///
/// **Where it shows.** The script is drawn by one surface at a time: the expanded notch, or the
/// optional panel beneath the camera while it is open. The script scrolls only while a surface
/// shows it. The notch's view reports that through `notchViewAppeared()` and
/// `notchViewDisappeared()`.
@Observable
@MainActor
final class TeleprompterModel {
  enum Surface: Equatable {
    case notch
    case panel
  }

  enum CommandKey {
    static let togglePlayback = "teleprompter.toggle"
    static let restart = "teleprompter.restart"
    static let togglePanel = "teleprompter.panel"
  }

  static let preferencesKey = "preferences"

  private(set) var preferences: TeleprompterPreferences
  private(set) var scriptText: String
  /// Why the saved script could not be loaded, until the user writes a new one.
  private(set) var notice: String?
  private(set) var playback: TeleprompterPlayback
  private(set) var isPanelOpen = false
  private(set) var isStopped = false
  private(set) var isHovering = false

  @ObservationIgnored private let context: PluginContext
  @ObservationIgnored private let clock: TeleprompterClock
  @ObservationIgnored private let store: any TeleprompterScriptStore
  @ObservationIgnored private let panel: any TeleprompterPanelPresenting

  /// How many views of the expanded notch exist. A counter, not a flag, so that a view that is
  /// replaced (disappear after the new one's appear) does not hide the script by mistake.
  @ObservationIgnored private var notchViewCount = 0
  @ObservationIgnored private var contentHeight = 0.0
  @ObservationIgnored private var viewportHeight = 0.0
  @ObservationIgnored private var endTask: Task<Void, Never>?
  /// The end of the script when `endTask` was armed, so an event that cannot move it keeps the task.
  @ObservationIgnored private var endTaskDeadline: TimeInterval?
  @ObservationIgnored private var generation = 0

  init(
    context: PluginContext,
    clock: TeleprompterClock,
    store: any TeleprompterScriptStore,
    panel: any TeleprompterPanelPresenting
  ) {
    self.context = context
    self.clock = clock
    self.store = store
    self.panel = panel
    let preferences =
      context.preference(TeleprompterPreferences.self, forKey: Self.preferencesKey)
      ?? TeleprompterPreferences()
    self.preferences = preferences
    self.playback = TeleprompterPlayback(speed: preferences.speed)
    let loaded = store.load()
    scriptText = loaded.text
    notice = loaded.notice
    publishCommands()
  }

  // MARK: Reading state

  var activeSurface: Surface { isPanelOpen ? .panel : .notch }
  var isPlaying: Bool { playback.isPlaying }
  /// True while the text moves. The views pause their frame callback when it is false.
  var isRunning: Bool { playback.isRunning }
  /// The pointer is over a script that would otherwise scroll.
  var isPausedByHover: Bool { preferences.pausesOnHover && isHovering && playback.isPlaying }
  var hasScript: Bool { !scriptText.allSatisfy(\.isWhitespace) }
  var scriptByteCount: Int { scriptText.utf8.count }

  /// How far the text is scrolled up now, in points.
  func offset() -> Double {
    playback.offset(at: clock.uptime())
  }

  /// A blank script has nothing to scroll, whatever its surface measured last.
  private var scrolledHeight: Double { hasScript ? contentHeight : 0 }

  private var isVisible: Bool { notchViewCount > 0 || isPanelOpen }

  // MARK: Playback

  func play() { updatePlayback { $0.play(at: $1) } }
  func pause() { updatePlayback { $0.pause(at: $1) } }
  func togglePlayback() { updatePlayback { $0.toggle(at: $1) } }
  func restart() { updatePlayback { $0.restart(at: $1) } }

  // MARK: Preferences

  func setSpeed(_ value: Double) {
    let speed = TeleprompterLimits.clampSpeed(value)
    updatePreferences { $0.speed = speed }
    updatePlayback { $0.setSpeed(speed, at: $1) }
  }

  func setFontSize(_ value: Double) {
    updatePreferences { $0.fontSize = TeleprompterLimits.clampFontSize(value) }
  }

  func adjustFontSize(by step: Double) {
    setFontSize(preferences.fontSize + step)
  }

  func setOpacity(_ value: Double) {
    updatePreferences { $0.opacity = TeleprompterLimits.clampOpacity(value) }
  }

  func setMirrored(_ isMirrored: Bool) {
    updatePreferences { $0.isMirrored = isMirrored }
  }

  func setPausesOnHover(_ pauses: Bool) {
    updatePreferences { $0.pausesOnHover = pauses }
    updateHold()
  }

  // MARK: Script

  /// Stores the script and starts it over, stopped. Nothing changes when it cannot be saved.
  @discardableResult
  func saveScript(_ text: String) -> TeleprompterScriptError? {
    guard !isStopped, context.isActive else { return .writeFailed }
    do {
      try store.save(text)
    } catch {
      return error
    }
    scriptText = text
    notice = nil
    updatePlayback {
      $0.pause(at: $1)
      $0.restart(at: $1)
      $0.setMetrics(contentHeight: scrolledHeight, viewportHeight: viewportHeight, at: $1)
    }
    return nil
  }

  // MARK: Surfaces

  func notchViewAppeared() {
    guard !isStopped else { return }
    notchViewCount += 1
    updateHold()
  }

  func notchViewDisappeared() {
    guard !isStopped else { return }
    notchViewCount = max(0, notchViewCount - 1)
    // A removed view does not reliably report that the pointer left it.
    if notchViewCount == 0, !isPanelOpen { isHovering = false }
    updateHold()
  }

  /// The pointer entered or left the script. Ignored from a surface that does not show it.
  func setHovering(_ hovering: Bool, on surface: Surface) {
    guard !isStopped, surface == activeSurface, isHovering != hovering else { return }
    isHovering = hovering
    updateHold()
  }

  /// A surface measured the script and its own height. Ignored from a surface that does not show
  /// it, and when the change is only layout noise.
  func updateLayout(contentHeight: Double, viewportHeight: Double, on surface: Surface) {
    guard !isStopped, surface == activeSurface else { return }
    let content = TeleprompterLimits.sanitizeLength(contentHeight)
    let viewport = TeleprompterLimits.sanitizeLength(viewportHeight)
    let tolerance = TeleprompterLimits.layoutTolerance
    guard
      abs(content - self.contentHeight) >= tolerance
        || abs(viewport - self.viewportHeight) >= tolerance
    else { return }
    self.contentHeight = content
    self.viewportHeight = viewport
    updatePlayback {
      $0.setMetrics(contentHeight: scrolledHeight, viewportHeight: viewport, at: $1)
    }
  }

  func showPanel() {
    guard !isStopped, context.isActive, !isPanelOpen else { return }
    let measured = (content: contentHeight, viewport: viewportHeight)
    isPanelOpen = true
    surfaceDidChange()
    guard panel.show(model: self) else {
      // The notch's view is still there and will not measure again, so give its measurement back.
      isPanelOpen = false
      surfaceDidChange()
      contentHeight = measured.content
      viewportHeight = measured.viewport
      updatePlayback {
        $0.setMetrics(contentHeight: scrolledHeight, viewportHeight: viewportHeight, at: $1)
      }
      return
    }
    publishCommands()
  }

  func hidePanel() {
    guard !isStopped, isPanelOpen else { return }
    isPanelOpen = false
    panel.hide()
    surfaceDidChange()
    publishCommands()
  }

  func togglePanel() {
    if isPanelOpen { hidePanel() } else { showPanel() }
  }

  // MARK: Lifecycle

  /// Synchronous. Ends the task and closes the panel; every later call is ignored.
  func stop() {
    guard !isStopped else { return }
    isStopped = true
    generation += 1
    endTask?.cancel()
    endTask = nil
    endTaskDeadline = nil
    isPanelOpen = false
    panel.hide()
    // Views that are still on screen for a moment must stop asking for frames.
    playback.pause(at: clock.uptime())
    context.setCommands([])
  }

  // MARK: Internals

  /// The one place that changes playback: applies `change` at the current time and, because the
  /// moment the script ends has moved, arms the one task again.
  private func updatePlayback(_ change: (inout TeleprompterPlayback, TimeInterval) -> Void) {
    guard !isStopped, context.isActive else { return }
    let wasPlaying = playback.isPlaying
    change(&playback, clock.uptime())
    armEndTask()
    if wasPlaying != playback.isPlaying { publishCommands() }
  }

  /// The script is held while no surface shows it, and while the pointer is over it if the user
  /// wants that.
  private func updateHold() {
    let hold = !isVisible || (preferences.pausesOnHover && isHovering)
    updatePlayback { $0.setHeld(hold, at: $1) }
  }

  /// A new surface starts with nothing measured and nothing hovered.
  private func surfaceDidChange() {
    isHovering = false
    contentHeight = 0
    viewportHeight = 0
    updatePlayback {
      $0.setMetrics(contentHeight: 0, viewportHeight: 0, at: $1)
    }
    updateHold()
  }

  /// Arms the end-of-script task, or keeps the one already armed.
  ///
  /// `waitForEnd` recomputes its deadline after every wake, so a change that only pauses or holds
  /// the script does not need a new task. Hovering used to cancel and rebuild it on every pointer
  /// event; now only a shorter deadline replaces it.
  private func armEndTask() {
    guard !isStopped, context.isActive, playback.isRunning else {
      generation += 1
      endTask?.cancel()
      endTask = nil
      endTaskDeadline = nil
      return
    }
    let deadline = playback.timeUntilEnd(at: clock.uptime()).map { clock.uptime() + $0 }
    // A deadline that did not move leaves the armed task alone: `waitForEnd` recomputes it after
    // every wake. Hovering the script used to cancel and rebuild the task on every pointer event.
    if let endTask, !endTask.isCancelled, endTaskDeadline == deadline { return }
    generation += 1
    endTask?.cancel()
    let current = generation
    endTaskDeadline = deadline
    endTask = context.run { [weak self] in
      await self?.waitForEnd(generation: current)
    }
  }

  private func waitForEnd(generation current: Int) async {
    while !Task.isCancelled, generation == current, !isStopped {
      guard let remaining = playback.timeUntilEnd(at: clock.uptime()) else { return }
      do {
        try await clock.sleep(remaining)
      } catch {
        return
      }
      guard !Task.isCancelled, generation == current, !isStopped else { return }
      // A sleep can end early, so ask the machine instead of assuming the end.
      let wasPlaying = playback.isPlaying
      playback.sync(at: clock.uptime())
      if wasPlaying != playback.isPlaying { publishCommands() }
      if !playback.isRunning {
        endTask = nil
        endTaskDeadline = nil
        return
      }
    }
  }

  private func updatePreferences(_ change: (inout TeleprompterPreferences) -> Void) {
    guard !isStopped else { return }
    var next = preferences
    change(&next)
    guard next != preferences else { return }
    preferences = next
    // The only failure is an inactive context, which means the plugin is being disabled.
    try? context.setPreference(next, forKey: Self.preferencesKey)
  }

  private func publishCommands() {
    guard !isStopped else { return }
    let keywords = ["teleprompter", "script", "prompter"]
    context.setCommands([
      PluginCommand(
        key: CommandKey.togglePlayback,
        title: isPlaying ? L10n.string("Pause Teleprompter") : L10n.string("Play Teleprompter"),
        keywords: keywords + ["scroll", "play", "pause"],
        systemImage: isPlaying ? "pause.fill" : "play.fill"
      ) { [weak self] in self?.togglePlayback() },
      PluginCommand(
        key: CommandKey.restart,
        title: L10n.string("Restart Teleprompter"),
        keywords: keywords + ["top", "reset", "rewind"],
        systemImage: "arrow.counterclockwise"
      ) { [weak self] in self?.restart() },
      PluginCommand(
        key: CommandKey.togglePanel,
        title: isPanelOpen
          ? L10n.string("Hide Teleprompter Under Camera")
          : L10n.string("Show Teleprompter Under Camera"),
        keywords: keywords + ["panel", "camera", "window", "screen sharing"],
        systemImage: "rectangle.topthird.inset.filled"
      ) { [weak self] in self?.togglePanel() },
    ])
  }
}
