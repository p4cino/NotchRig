#if os(macOS)
  import ImageIO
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
            MiniArtworkView(data: session.artwork, size: Self.artworkSize)
            VStack(alignment: .leading, spacing: 4) {
              topRow(for: snapshot)
              MiniScrubBar(snapshot: snapshot) { media.send(.seek(to: $0), to: sourceID) }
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
          Button("Previous Track", systemImage: "backward.fill") {
            media.send(.previous, to: sourceID)
          }
          Button(
            snapshot.isPlaying ? "Pause" : "Play",
            systemImage: snapshot.isPlaying ? "pause.fill" : "play.fill"
          ) {
            media.togglePlayback(of: sourceID)
          }
          .frame(width: 14)
          Button("Next Track", systemImage: "forward.fill") {
            media.send(.next, to: sourceID)
          }
        }
        .font(.caption)
        .labelStyle(.iconOnly)
        .buttonStyle(.plain)
      }
    }
  }

  private struct MiniArtworkView: View {
    let data: Data?
    let size: CGFloat

    @Environment(\.displayScale) private var displayScale
    @State private var image: CGImage?

    var body: some View {
      ZStack {
        if let image {
          Image(decorative: image, scale: displayScale)
            .resizable()
            .scaledToFill()
        } else {
          Rectangle().fill(.quaternary)
          Image(systemName: "music.note")
            .font(.system(size: size / 2.5))
            .foregroundStyle(.secondary)
        }
      }
      .frame(width: size, height: size)
      .clipShape(.rect(cornerRadius: 8))
      .accessibilityHidden(true)
      .task(id: data) {
        guard let data else {
          image = nil
          return
        }
        let thumbnail = await Self.thumbnail(of: data, maximumPixels: size * displayScale)
        if !Task.isCancelled {
          image = thumbnail
        }
      }
    }

    /// Decodes off the main actor so oversized cover art never stalls UI updates.
    @concurrent
    private nonisolated static func thumbnail(
      of data: Data,
      maximumPixels: CGFloat
    ) async -> CGImage? {
      let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: maximumPixels,
      ]
      guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
      return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
  }

  private struct MiniScrubBar: View {
    let snapshot: PlaybackSnapshot
    let onSeek: (TimeInterval) -> Void

    @State private var draft: TimeInterval?
    @State private var isEditing = false

    var body: some View {
      if let duration = snapshot.track.duration {
        TimelineView(
          .animation(minimumInterval: 0.25, paused: !snapshot.isPlaying || draft != nil)
        ) { timeline in
          if let elapsed = draft ?? snapshot.elapsed(at: timeline.date) {
            HStack(spacing: 6) {
              timeText(elapsed, rounding: .down)
              slider(elapsed, duration: duration)
              timeText(duration - elapsed, rounding: .up, prefix: "-")
            }
          }
        }
      } else if let startDate = snapshot.startDate {
        Label {
          Text(timerInterval: startDate...Date.distantFuture, countsDown: false)
            .monospacedDigit()
        } icon: {
          Image(systemName: "dot.radiowaves.left.and.right")
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
      }
    }

    private func slider(_ elapsed: TimeInterval, duration: TimeInterval) -> some View {
      Slider(
        value: Binding {
          min(max(0, elapsed), duration)
        } set: {
          if isEditing {
            draft = $0
          } else {
            onSeek($0)
          }
        },
        in: 0...duration
      ) {
        Text("Position")
      } onEditingChanged: { editing in
        isEditing = editing
        if !editing, let draft {
          onSeek(draft)
          self.draft = nil
        }
      }
      .labelsHidden()
      .controlSize(.mini)
      .accessibilityValue(Text(format(elapsed, rounding: .down)))
    }

    private func timeText(
      _ interval: TimeInterval,
      rounding: FloatingPointRoundingRule,
      prefix: String = ""
    ) -> some View {
      Text(prefix + format(interval, rounding: rounding))
        .font(.caption2.monospacedDigit())
        .foregroundStyle(.secondary)
        .fixedSize()
    }

    private func format(_ interval: TimeInterval, rounding: FloatingPointRoundingRule) -> String {
      let clamped = max(0, interval)
      let rounded = clamped.rounded(rounding)
      return Duration.seconds(clamped).formatted(
        .time(
          pattern: rounded >= 3600
            ? .hourMinuteSecond(padHourToLength: 1, roundFractionalSeconds: rounding)
            : .minuteSecond(padMinuteToLength: 1, roundFractionalSeconds: rounding)))
    }
  }
#endif
