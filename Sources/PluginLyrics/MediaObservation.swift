import Foundation
import Observation
import PluginMediaCore

/// Projection of `MediaCoordinator`'s active playback state.
///
/// Omits artwork and error fields so cover downloads and unrelated errors do not trigger
/// redundant lyrics resynchronization.
struct ObservedPlayback: Equatable, Sendable {
  let source: MediaSource.ID
  let snapshot: PlaybackSnapshot

  init?(source: MediaSource.ID?, session: MediaSession?) {
    guard let source, let snapshot = session?.snapshot else { return nil }
    self.source = source
    self.snapshot = snapshot
  }
}

/// Observes `MediaCoordinator`'s active source and snapshot using `withObservationTracking`.
///
/// Intentionally avoids `Observations`: Swift 6.3 (Xcode 26) miscompiles main-actor closures
/// passed to `Observations` (see `ARCHITECTURE.md` §3 and `PresentationObserver`).
@MainActor
final class MediaObservation {
  private let media: MediaCoordinator
  private let onChange: @MainActor (ObservedPlayback?) -> Void
  private var latest: ObservedPlayback?
  private var isStopped = false

  init(
    media: MediaCoordinator,
    onChange: @escaping @MainActor (ObservedPlayback?) -> Void
  ) {
    self.media = media
    self.onChange = onChange
    latest = track()
    onChange(latest)
  }

  func stop() {
    isStopped = true
  }

  private func track() -> ObservedPlayback? {
    withObservationTracking {
      let source = media.activeSource
      let session = source.flatMap { media.session($0) }
      return ObservedPlayback(source: source, session: session)
    } onChange: { [weak self] in
      // Called just before the change takes effect, so read the new value on the next turn.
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
