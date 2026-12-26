#if os(macOS)
  import NotchPluginSDK
  import SwiftUI

  /// The expanded notch content of a media plugin: its own player, with a switcher to the others.
  public struct NowPlayingView: View {
    private static let artworkSize: CGFloat = 116

    private let media: MediaCoordinator
    private let home: MediaSource.ID

    /// Source picked in the switcher. It may disappear, because its plugin can be disabled.
    @State private var selection: MediaSource.ID?

    /// - Parameter home: The source of the plugin whose tab this is.
    public init(media: MediaCoordinator, home: MediaSource.ID) {
      self.media = media
      self.home = home
    }

    public var body: some View {
      if let session = selection.flatMap(media.session) ?? media.session(home) {
        HStack(spacing: 16) {
          ArtworkView(data: session.artwork, size: Self.artworkSize)
          VStack(alignment: .leading, spacing: 8) {
            if media.sessions.count > 1 {
              sourcePicker(selected: session.id)
            }
            details(of: session)
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: session.id) { media.refresh(session.id) }
        .task(id: session.snapshot.flatMap(ArtworkKey.init)) { media.loadArtwork(for: session.id) }
      }
    }

    private func sourcePicker(selected: MediaSource.ID) -> some View {
      Picker(
        "Source",
        selection: Binding {
          selected
        } set: {
          selection = $0
          media.select($0)
        }
      ) {
        ForEach(media.sessions) { session in
          Label(session.source.name, systemImage: session.source.systemImage)
            .tag(session.id)
        }
      }
      .pickerStyle(.segmented)
      .labelsHidden()
      .controlSize(.small)
      .fixedSize()
    }

    @ViewBuilder private func details(of session: MediaSession) -> some View {
      let name = session.source.name
      switch session.state {
      case .notRunning:
        message("\(name) is not running")
        Button("Open \(name)") { media.launch(session.id) }
        errorText(session)
      case .needsAccess(isDenied: false):
        message("Allow access to see and control what \(name) is playing")
        Button("Connect \(name)") { media.connect(session.id) }
          .buttonStyle(.notchProminent)
        errorText(session)
      case .needsAccess(isDenied: true):
        AutomationDeniedView(name: name)
      case .idle:
        message("Nothing is playing")
        Button("Play", systemImage: "play.fill") { media.send(.play, to: session.id) }
        errorText(session)
      case .loaded(let snapshot):
        trackText(snapshot.track)
        ScrubBar(snapshot: snapshot) { media.send(.seek(to: $0), to: session.id) }
          .id(snapshot.track.id)
        HStack(spacing: 16) {
          TransportControls(isPlaying: snapshot.isPlaying) { media.send($0, to: session.id) }
          errorText(session)
        }
      }
    }

    private func trackText(_ track: MediaTrack) -> some View {
      let details = [track.artist, track.album].filter { !$0.isEmpty }
      return VStack(alignment: .leading, spacing: 2) {
        Text(track.title)
          .font(.headline)
        if !details.isEmpty {
          Text(details.joined(separator: " · "))
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
      }
      .lineLimit(1)
      .accessibilityElement(children: .combine)
    }

    private func message(_ text: String) -> some View {
      Text(text)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func errorText(_ session: MediaSession) -> some View {
      switch session.error {
      case .accessDenied:
        AutomationDeniedView(name: session.source.name)
      case .playerNotInstalled:
        errorText("\(session.source.name) is not installed")
      case .launchFailed:
        errorText("\(session.source.name) could not be opened")
      case .commandFailed, .playerNotRunning:
        errorText("\(session.source.name) did not respond")
      case nil:
        EmptyView()
      }
    }

    private func errorText(_ text: String) -> some View {
      Text(text)
        .font(.caption)
        .foregroundStyle(.red)
    }
  }

  private struct TransportControls: View {
    let isPlaying: Bool
    let send: (PlaybackCommand) -> Void

    var body: some View {
      HStack(spacing: 16) {
        Button("Previous Track", systemImage: "backward.fill") { send(.previous) }
        Button(isPlaying ? "Pause" : "Play", systemImage: isPlaying ? "pause.fill" : "play.fill") {
          send(isPlaying ? .pause : .play)
        }
        .font(.title)
        .frame(width: 28)
        Button("Next Track", systemImage: "forward.fill") { send(.next) }
      }
      .font(.title3)
      .labelStyle(.iconOnly)
      .buttonStyle(.plain)
    }
  }

  private struct AutomationDeniedView: View {
    private static let settings = URL(
      string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")

    let name: String

    var body: some View {
      VStack(alignment: .leading, spacing: 2) {
        Text("Access to \(name) is turned off")
          .foregroundStyle(.secondary)
        if let settings = Self.settings {
          Link("Open Automation Settings", destination: settings)
        }
      }
      .font(.caption)
    }
  }
#endif
