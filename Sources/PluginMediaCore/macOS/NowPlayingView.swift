#if os(macOS)
  import NotchPluginSDK
  import SwiftUI

  /// The expanded notch content of a media plugin: its own player, with a switcher to the others.
  ///
  /// Below the player it lists the tracks that play next, for a source that exposes its queue.
  public struct NowPlayingView<QueueStatus: View>: View {
    private static var artworkSize: CGFloat { 116 }

    private let media: MediaCoordinator
    private let home: MediaSource.ID
    private let usesCoordinatorStatusView: Bool
    private let queueStatus: QueueStatus

    private init(
      media: MediaCoordinator,
      home: MediaSource.ID,
      usesCoordinatorStatusView: Bool,
      queueStatus: QueueStatus
    ) {
      self.media = media
      self.home = home
      self.usesCoordinatorStatusView = usesCoordinatorStatusView
      self.queueStatus = queueStatus
    }

    /// - Parameters:
    ///   - home: The source of the plugin whose tab this is.
    ///   - queueStatus: Shown under the player for `home` only, for what the queue needs from the
    ///     user, such as signing in. It is empty when there is nothing to ask.
    public init(
      media: MediaCoordinator,
      home: MediaSource.ID,
      @ViewBuilder queueStatus: () -> QueueStatus
    ) {
      self.init(
        media: media,
        home: home,
        usesCoordinatorStatusView: false,
        queueStatus: queueStatus()
      )
    }

    public var body: some View {
      if let session = media.activeSource.flatMap(media.session)
        ?? media.session(home)
        ?? media.sessions.first
      {
        VStack(alignment: .leading, spacing: 6) {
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
          if !session.upNext.isEmpty {
            UpNextList(
              tracks: session.upNext,
              canSkip: session.canSkipToQueuedTrack
            ) { track, index in
              media.playQueuedTrack(track, at: index, in: session.id)
            }
          }
          if !usesCoordinatorStatusView && session.id == home {
            queueStatus
          } else if usesCoordinatorStatusView, let statusView = media.statusView(for: session.id) {
            statusView
          }
        }
        .task(id: session.id) { media.refresh(session.id) }
        .task(id: session.snapshot.flatMap(ArtworkKey.init)) { media.loadArtwork(for: session.id) }
        .onAppear { media.setQueueVisible(true, for: session.id) }
        .onDisappear { media.setQueueVisible(false, for: session.id) }
        .onChange(of: session.id) { old, new in
          media.setQueueVisible(false, for: old)
          media.setQueueVisible(true, for: new)
        }
      }
    }

    private func sourcePicker(selected: MediaSource.ID) -> some View {
      Picker(
        L10n.string("Source"),
        selection: Binding {
          selected
        } set: {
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
        message(L10n.format("%@ is not running", name))
        Button(L10n.format("Open %@", name)) { media.launch(session.id) }
        errorText(session)
      case .needsAccess(isDenied: false):
        message(L10n.format("Allow access to see and control what %@ is playing", name))
        Button(L10n.format("Connect %@", name)) { media.connect(session.id) }
          .buttonStyle(.notchProminent)
        errorText(session)
      case .needsAccess(isDenied: true):
        AutomationDeniedView(name: name)
      case .idle:
        message(L10n.string("Nothing is playing"))
        Button(L10n.string("Play"), systemImage: "play.fill") { media.send(.play, to: session.id) }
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
        errorText(L10n.format("%@ is not installed", session.source.name))
      case .launchFailed:
        errorText(L10n.format("%@ could not be opened", session.source.name))
      case .commandFailed, .playerNotRunning:
        errorText(L10n.format("%@ did not respond", session.source.name))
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

  extension NowPlayingView where QueueStatus == EmptyView {
    /// - Parameter home: The source of the plugin whose tab this is.
    public init(media: MediaCoordinator, home: MediaSource.ID) {
      self.init(
        media: media,
        home: home,
        usesCoordinatorStatusView: true,
        queueStatus: EmptyView()
      )
    }
  }

  /// "Playing Next": a short list that scrolls, so it never pushes the player out of the notch.
  private struct UpNextList: View {
    let tracks: [MediaTrack]
    let canSkip: Bool
    let onSelect: (MediaTrack, Int) -> Void

    var body: some View {
      VStack(alignment: .leading, spacing: 2) {
        Text(L10n.string("Playing Next"))
          .font(.caption.weight(.semibold))
          .foregroundStyle(.secondary)
        ScrollView(.vertical) {
          VStack(alignment: .leading, spacing: 1) {
            ForEach(Array(tracks.enumerated()), id: \.offset) { index, track in
              if canSkip {
                Button {
                  onSelect(track, index)
                } label: {
                  rowContent(for: track)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.format("Play %@", line(for: track)))
              } else {
                rowContent(for: track)
              }
            }
          }
          .font(.caption)
        }
        .scrollIndicators(.hidden)
        .frame(maxHeight: 40)
      }
      .accessibilityElement(children: .contain)
    }

    private func rowContent(for track: MediaTrack) -> some View {
      HStack(spacing: 8) {
        Text(line(for: track))
          .lineLimit(1)
          .frame(maxWidth: .infinity, alignment: .leading)
        if let duration = track.duration {
          Text(formatDuration(duration))
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .fixedSize()
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func line(for track: MediaTrack) -> String {
      track.artist.isEmpty ? track.title : "\(track.title) · \(track.artist)"
    }

    private func formatDuration(_ interval: TimeInterval) -> String {
      let clamped = max(0, interval)
      let rounded = clamped.rounded(.down)
      return Duration.seconds(clamped).formatted(
        .time(
          pattern: rounded >= 3600
            ? .hourMinuteSecond(padHourToLength: 1, roundFractionalSeconds: .down)
            : .minuteSecond(padMinuteToLength: 1, roundFractionalSeconds: .down)))
    }
  }

  private struct TransportControls: View {
    let isPlaying: Bool
    let send: (PlaybackCommand) -> Void

    var body: some View {
      HStack(spacing: 16) {
        Button(L10n.string("Previous Track"), systemImage: "backward.fill") { send(.previous) }
        Button(
          isPlaying ? L10n.string("Pause") : L10n.string("Play"),
          systemImage: isPlaying ? "pause.fill" : "play.fill"
        ) {
          send(isPlaying ? .pause : .play)
        }
        .font(.title)
        .frame(width: 28)
        Button(L10n.string("Next Track"), systemImage: "forward.fill") { send(.next) }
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
        Text(L10n.format("Access to %@ is turned off", name))
          .foregroundStyle(.secondary)
        if let settings = Self.settings {
          Link(L10n.string("Open Automation Settings"), destination: settings)
        }
      }
      .font(.caption)
    }
  }
#endif
