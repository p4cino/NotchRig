import Foundation
import NotchPluginSDK
import PluginMediaCore

/// The scripted Spotify player, plus the queue of the Web API.
///
/// Everything about playback stays with `ScriptedPlayerProvider`. This type only listens to its
/// state, so the queue model knows when to read again, and forwards the visibility of the list.
@MainActor
final class SpotifyQueueProvider: MediaQueueProvider {
  private let player: ScriptedPlayerProvider
  private let model: SpotifyQueueModel

  init(player: ScriptedPlayerProvider, model: SpotifyQueueModel) {
    self.player = player
    self.model = model
  }

  var source: MediaSource { player.source }

  func start(onChange: @escaping @MainActor (MediaProviderState) -> Void) {
    player.start { [weak model] state in
      model?.playbackDidChange(state)
      onChange(state)
    }
  }

  func stop() {
    player.stop()
    model.stop()
  }

  func refresh() { player.refresh() }
  func connect() async throws { try await player.connect() }
  func launch() async throws { try await player.launch() }
  func send(_ command: PlaybackCommand) async throws { try await player.send(command) }
  func loadArtwork(for track: MediaTrack) async throws -> Data? {
    try await player.loadArtwork(for: track)
  }

  func observeQueue(onChange: @escaping @MainActor ([MediaTrack]) -> Void) {
    model.observeQueue(onChange)
  }

  func queueVisibilityDidChange(isVisible: Bool) {
    model.setVisible(isVisible)
  }
}
