#if os(macOS)
  import PluginMediaCore
  import SwiftUI

  /// Compact floating YouTube Music playback overlay.
  struct MiniPlayerView: View {
    private static let cornerRadius: CGFloat = 16
    private static let artworkSize: CGFloat = 44

    let media: MediaCoordinator
    let sourceID: MediaSource.ID
    let surface: MiniPlayerHostAppearance.Surface
    var glass = MiniPlayerHostAppearance.Glass()

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    /// Reduce Transparency and Increase Contrast turn the glass into nearly opaque black.
    private var effectiveGlass: MiniPlayerHostAppearance.Glass {
      reduceTransparency || contrast == .increased ? .accessible : glass
    }

    var body: some View {
      Group {
        if let session = media.session(sourceID), let snapshot = session.snapshot {
          HStack(spacing: 10) {
            ArtworkView(
              data: session.artwork, size: Self.artworkSize, cornerRadius: 8, placeholderScale: 2.5)
            VStack(alignment: .leading, spacing: 4) {
              topRow(for: snapshot)
              ScrubBar(snapshot: snapshot, spacing: 6, labelFont: .caption2) {
                media.send(.seek(to: $0), to: sourceID)
              }
              .id(snapshot.track.id)
            }
          }
          .padding(.horizontal, 12)
          .padding(.vertical, 10)
          .task(id: snapshot.track.id) { media.loadArtwork(for: sourceID) }
        }
      }
      .frame(width: MiniPlayerGeometry.defaultWidth, height: MiniPlayerGeometry.defaultHeight)
      .background { surfaceBackground }
      .clipShape(shape)
      .environment(\.colorScheme, .dark)
    }

    private var shape: RoundedRectangle {
      RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
    }

    @ViewBuilder
    private var surfaceBackground: some View {
      ZStack {
        switch surface {
        case .liquidGlass:
          Color.clear
            .glassEffect(.regular.tint(.black.opacity(effectiveGlass.tintOpacity)), in: shape)
          shape
            .fill(
              LinearGradient(
                colors: [
                  .black.opacity(effectiveGlass.scrimTopOpacity),
                  .black.opacity(effectiveGlass.scrimBottomOpacity),
                ],
                startPoint: .top,
                endPoint: .bottom
              )
            )
        case .classicBlack:
          shape
            .fill(.black)
        }
        shape
          .strokeBorder(
            .white.opacity(surface == .liquidGlass ? effectiveGlass.edgeOpacity : 0.12),
            lineWidth: 1)
      }
    }

    private func topRow(for snapshot: PlaybackSnapshot) -> some View {
      HStack(spacing: 6) {
        VStack(alignment: .leading, spacing: 1) {
          Text(snapshot.track.title)
            .font(.caption.weight(.semibold))
          if !snapshot.track.artist.isEmpty {
            Text(snapshot.track.artist)
              .font(.caption2)
              .foregroundStyle(.secondary)
          }
        }
        .lineLimit(1)
        .truncationMode(.tail)
        .frame(maxWidth: .infinity, alignment: .leading)

        HStack(spacing: 8) {
          Button(L10n.string("Previous Track"), systemImage: "backward.fill") {
            media.send(.previous, to: sourceID)
          }
          Button(
            snapshot.isPlaying ? L10n.string("Pause") : L10n.string("Play"),
            systemImage: snapshot.isPlaying ? "pause.fill" : "play.fill"
          ) {
            media.togglePlayback(of: sourceID)
          }
          .frame(width: 14)
          Button(L10n.string("Next Track"), systemImage: "forward.fill") {
            media.send(.next, to: sourceID)
          }
        }
        .font(.caption)
        .labelStyle(.iconOnly)
        .buttonStyle(.plain)
      }
    }
  }
#endif
