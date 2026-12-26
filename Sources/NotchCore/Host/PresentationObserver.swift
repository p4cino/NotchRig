import Observation

/// Delivers the hub's presentation once at the start and again after each change.
///
/// Changes made in one main-actor turn are delivered together, and nothing runs in between.
///
/// The standard library's `Observations` sequence would do the same, but Swift 6.3 (Xcode 26)
/// miscompiles main-actor closures passed to it.
@MainActor
final class PresentationObserver {
  private let hub: NotchHub
  private let apply: @MainActor (NotchPresentation?) -> Void
  private var latest: NotchPresentation?

  /// Observation ends when the observer is released.
  init(hub: NotchHub, apply: @escaping @MainActor (NotchPresentation?) -> Void) {
    self.hub = hub
    self.apply = apply
    latest = track()
    apply(latest)
  }

  private func track() -> NotchPresentation? {
    withObservationTracking {
      hub.presentation
    } onChange: { [weak self] in
      // Called just before the change takes effect, so read the new value in a later turn.
      Task { @MainActor in self?.update() }
    }
  }

  private func update() {
    let presentation = track()
    guard presentation != latest else { return }
    latest = presentation
    apply(presentation)
  }
}
