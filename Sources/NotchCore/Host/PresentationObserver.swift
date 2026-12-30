import Observation

/// Snapshot of the hub state cached by `NotchWindowController` so pointer events run in O(1)
/// without reading observable properties on `NotchRig`.
struct NotchWindowState: Equatable, Sendable {
  let presentation: NotchPresentation?
  let hoverZones: HoverZones?
  let hoverConfiguration: HoverStateMachine.Configuration
  let mode: NotchHostModel.Mode
}

/// Delivers the hub's window state once at the start and again after each change.
///
/// Changes made in one main-actor turn are delivered together, and nothing runs in between.
///
/// The standard library's `Observations` sequence would do the same, but Swift 6.3 (Xcode 26)
/// miscompiles main-actor closures passed to it.
@MainActor
final class PresentationObserver {
  private let hub: NotchRig
  private let apply: @MainActor (NotchWindowState) -> Void
  private var latest: NotchWindowState?

  /// Observation ends when the observer is released.
  init(hub: NotchRig, apply: @escaping @MainActor (NotchWindowState) -> Void) {
    self.hub = hub
    self.apply = apply
    let initial = track()
    latest = initial
    apply(initial)
  }

  /// Convenience initializer delivering only presentation changes.
  convenience init(hub: NotchRig, apply: @escaping @MainActor (NotchPresentation?) -> Void) {
    var hasDelivered = false
    var lastPresentation: NotchPresentation?
    self.init(hub: hub) { state in
      guard !hasDelivered || state.presentation != lastPresentation else { return }
      hasDelivered = true
      lastPresentation = state.presentation
      apply(state.presentation)
    }
  }

  private func track() -> NotchWindowState {
    withObservationTracking {
      NotchWindowState(
        presentation: hub.presentation,
        hoverZones: hub.hoverZones,
        hoverConfiguration: hub.hoverConfiguration,
        mode: hub.host.mode
      )
    } onChange: { [weak self] in
      // Called just before the change takes effect, so read the new value in a later turn.
      Task { @MainActor in self?.update() }
    }
  }

  private func update() {
    let state = track()
    guard state != latest else { return }
    latest = state
    apply(state)
  }
}
