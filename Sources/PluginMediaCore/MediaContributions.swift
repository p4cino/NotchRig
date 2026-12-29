import NotchPluginSDK

enum ActivityKey {
  static let nowPlaying = "now-playing"
}

enum CommandKey {
  static let toggle = "playback.toggle"
  static let next = "playback.next"
  static let previous = "playback.previous"
  static let open = "player.open"
  static let connect = "player.connect"
  static let select = "source.select"
}

extension MediaSession {
  /// Shows the remaining time while playing. `nil` when nothing is loaded.
  var liveActivity: LiveActivity? {
    guard let snapshot else { return nil }
    let track = snapshot.track
    let content: LiveActivity.Content =
      if !snapshot.isPlaying {
        .text("Paused")
      } else if let interval = snapshot.playbackInterval {
        .countdown(interval)
      } else if track.duration == nil, let startDate = snapshot.startDate {
        .elapsed(since: startDate)
      } else {
        .text(track.title)
      }
    return LiveActivity(
      key: ActivityKey.nowPlaying,
      title: track.artist.isEmpty ? track.title : "\(track.title), \(track.artist)",
      systemImage: snapshot.isPlaying ? source.systemImage : "pause",
      content: content,
      priority: snapshot.isPlaying ? .standard : .ambient,
      relevantContexts: [.media],
      thumbnailData: snapshot.isPlaying ? artwork : nil
    )
  }

  /// Offers only the actions that make sense in the current state.
  func commands(
    isActive: Bool,
    isOnlySource: Bool,
    coordinator: MediaCoordinator
  ) -> [PluginCommand] {
    let id = source.id
    let name = source.name
    func command(
      _ key: String,
      _ title: String,
      _ keywords: [String],
      _ systemImage: String,
      action: @escaping @MainActor @Sendable (MediaCoordinator) -> Void
    ) -> PluginCommand {
      PluginCommand(
        key: key, title: title, keywords: ["music", "media"] + keywords, systemImage: systemImage
      ) { [weak coordinator] in
        coordinator.map(action)
      }
    }

    var commands: [PluginCommand] = []
    switch state {
    case .notRunning:
      commands.append(
        command(CommandKey.open, "Open \(name)", ["launch", "start"], "arrow.up.forward.app") {
          $0.launch(id)
        })
    case .needsAccess:
      commands.append(
        command(CommandKey.connect, "Connect \(name)", ["allow", "permission"], "link") {
          $0.connect(id)
        })
    case .idle:
      commands.append(
        command(CommandKey.toggle, "Play \(name)", ["resume", "song"], "play") {
          $0.togglePlayback(of: id)
        })
    case .loaded(let snapshot):
      let isPlaying = snapshot.isPlaying
      commands += [
        command(
          CommandKey.toggle, isPlaying ? "Pause \(name)" : "Play \(name)",
          isPlaying ? ["stop", "song"] : ["resume", "song"], isPlaying ? "pause" : "play"
        ) { $0.togglePlayback(of: id) },
        command(CommandKey.next, "Next Track in \(name)", ["skip", "song"], "forward.end") {
          $0.send(.next, to: id)
        },
        command(
          CommandKey.previous, "Previous Track in \(name)", ["back", "song"], "backward.end"
        ) { $0.send(.previous, to: id) },
      ]
    }
    if !isActive && !isOnlySource {
      commands.append(
        command(
          CommandKey.select, "Show \(name) in Notch", ["switch", "source"], source.systemImage
        ) { $0.select(id) })
    }
    return commands
  }
}
