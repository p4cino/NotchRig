import Foundation
import Observation
import PluginMediaCore

/// Reports `MediaCoordinator.activeSource` changes using `withObservationTracking`.
///
/// Uses `withObservationTracking` rather than `Observations` (see ARCHITECTURE.md §3). The change
/// is read on the next main-actor turn because `onChange` runs just before the new value is stored.
@MainActor
final class ActiveSourceObservation {
  private let media: MediaCoordinator
  private let onChange: @MainActor (MediaSource.ID?) -> Void
  private var latest: MediaSource.ID?
  private var isStopped = false

  init(media: MediaCoordinator, onChange: @escaping @MainActor (MediaSource.ID?) -> Void) {
    self.media = media
    self.onChange = onChange
    latest = track()
    onChange(latest)
  }

  /// Synchronous and idempotent: nothing is delivered after this returns.
  func stop() {
    isStopped = true
  }

  private func track() -> MediaSource.ID? {
    withObservationTracking {
      media.activeSource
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
