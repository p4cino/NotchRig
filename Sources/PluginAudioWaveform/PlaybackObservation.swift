import Foundation
import Observation
import PluginMediaCore

/// Reports whether each attached player is playing, whenever that list changes.
///
/// Uses `withObservationTracking`, not `Observations` (see ARCHITECTURE.md §3). The change is read
/// on the next main-actor turn, because `onChange` runs just before the new value is stored.
@MainActor
final class PlaybackObservation {
  private let media: MediaCoordinator
  private let onChange: @MainActor ([Bool]) -> Void
  private var latest: [Bool] = []
  private var isStopped = false

  /// Calls `onChange` once with the current state, then after each change.
  init(media: MediaCoordinator, onChange: @escaping @MainActor ([Bool]) -> Void) {
    self.media = media
    self.onChange = onChange
    latest = track()
    onChange(latest)
  }

  /// Nothing is delivered after this returns.
  func stop() {
    isStopped = true
  }

  private func track() -> [Bool] {
    withObservationTracking {
      media.sessions.map(\.isPlaying)
    } onChange: { [weak self] in
      Task { @MainActor [weak self] in
        self?.update()
      }
    }
  }

  private func update() {
    guard !isStopped else { return }
    let next = track()
    guard next != latest else { return }
    latest = next
    onChange(next)
  }
}
