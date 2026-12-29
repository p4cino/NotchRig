#if os(macOS)
  import NotchPluginSDK
  import SwiftUI

  /// Expanded notch view for synchronized and unsynced track lyrics.
  struct LyricsView: View {
    let model: LyricsModel

    var body: some View {
      VStack(alignment: .leading, spacing: 8) {
        LyricsHeaderView(query: model.activeQuery) {
          refreshButton
          popOutButton
        }
        LyricsContentBody(model: model)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .notchCard()
        if case .loaded(.synced) = model.loadState {
          Text(L10n.string("Lyrics from LRCLIB (HTTPS)"))
            .font(.caption2)
            .foregroundStyle(.tertiary)
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .preferredColorScheme(.dark)
    }

    private var refreshButton: some View {
      Button(L10n.string("Refresh Lyrics"), systemImage: "arrow.clockwise") {
        model.refresh()
      }
      .disabled(model.activeQuery == nil || model.loadState == .loading)
      .help(L10n.string("Refresh Lyrics"))
    }

    private var popOutButton: some View {
      Button(
        model.isPopOutOpen
          ? L10n.string("Close Lyrics Window") : L10n.string("Open Lyrics Window"),
        systemImage: model.isPopOutOpen ? "pip.exit" : "pip.enter"
      ) {
        model.togglePopOut()
      }
      .help(
        model.isPopOutOpen
          ? L10n.string("Close Lyrics Window") : L10n.string("Open Lyrics Window"))
    }
  }

  /// Shared header displaying the active track title and artist alongside trailing icon actions.
  struct LyricsHeaderView<Actions: View>: View {
    let query: LyricsTrackQuery?
    @ViewBuilder let actions: Actions

    var body: some View {
      HStack(spacing: 8) {
        VStack(alignment: .leading, spacing: 1) {
          Text(query?.title ?? L10n.string("Lyrics"))
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.primary)
            .lineLimit(1)
          if let artist = query?.artist, !artist.isEmpty {
            Text(artist)
              .font(.caption)
              .foregroundStyle(.secondary)
              .lineLimit(1)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        HStack(spacing: 6) {
          actions
        }
        .labelStyle(.iconOnly)
        .controlSize(.small)
        .buttonStyle(.notch)
      }
    }
  }

  /// Shared lyrics body handling idle, loading, error, instrumental, plain, and synced states.
  struct LyricsContentBody: View {
    let model: LyricsModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
      switch model.loadState {
      case .idle:
        centeredState {
          Text(L10n.string("Play a track to see synced lyrics"))
            .font(.callout.weight(.medium))
            .foregroundStyle(.primary)
          Text(L10n.string("Active track metadata is sent over HTTPS to LRCLIB."))
            .font(.caption)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
        }
      case .loading:
        centeredState {
          HStack(spacing: 8) {
            ProgressView()
              .controlSize(.small)
            Text(L10n.string("Loading lyrics from LRCLIB…"))
              .font(.callout)
              .foregroundStyle(.secondary)
          }
        }
      case .failed(let message):
        centeredState {
          Label(message, systemImage: "exclamationmark.triangle")
            .font(.callout)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
          Button(L10n.string("Try Again")) {
            model.refresh()
          }
          .buttonStyle(.notchProminent)
        }
      case .loaded(.instrumental):
        centeredState {
          Label(L10n.string("Instrumental track"), systemImage: "music.note")
            .font(.callout)
            .foregroundStyle(.secondary)
        }
      case .loaded(.notFound):
        centeredState {
          Text(L10n.string("No lyrics found on LRCLIB"))
            .font(.callout)
            .foregroundStyle(.secondary)
          if model.activeQuery != nil {
            Button(L10n.string("Try Again")) {
              model.refresh()
            }
            .buttonStyle(.notchProminent)
          }
        }
      case .loaded(.plain(let lines)):
        plainLyricsView(lines)
      case .loaded(.synced(let synced)):
        syncedLyricsView(synced.displayLines)
      }
    }

    private func centeredState<Content: View>(@ViewBuilder content: () -> Content) -> some View {
      VStack(spacing: 8) {
        content()
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func plainLyricsView(_ lines: [String]) -> some View {
      VStack(alignment: .leading, spacing: 6) {
        Text(L10n.string("Unsynced lyrics · LRCLIB"))
          .font(.caption)
          .foregroundStyle(.secondary)
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 4) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
              Text(line)
                .font(.callout)
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder
    private func syncedLyricsView(_ displayLines: [LyricLine]) -> some View {
      if displayLines.isEmpty {
        centeredState {
          Label(L10n.string("Instrumental track"), systemImage: "music.note")
            .font(.callout)
            .foregroundStyle(.secondary)
        }
      } else {
        ScrollViewReader { proxy in
          ScrollView {
            LazyVStack(alignment: .leading, spacing: 4) {
              ForEach(displayLines) { line in
                syncedLineRow(line, isActive: line.id == model.activeLineIndex)
                  .id(line.id)
              }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
          }
          .onAppear {
            scrollToActiveLine(with: proxy, lines: displayLines, animated: false)
          }
          .onChange(of: model.activeLineIndex) { _, _ in
            scrollToActiveLine(with: proxy, lines: displayLines, animated: true)
          }
        }
      }
    }

    private func syncedLineRow(_ line: LyricLine, isActive: Bool) -> some View {
      Button {
        model.seek(to: line)
      } label: {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
          Text(formatTimestamp(line.timestamp))
            .font(.caption.monospacedDigit())
            .foregroundStyle(isActive ? HierarchicalShapeStyle.primary : .tertiary)
            .frame(minWidth: 40, alignment: .leading)
          Text(line.text)
            .font(isActive ? .callout.weight(.bold) : .callout)
            .foregroundStyle(isActive ? .primary : .secondary)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
          RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(.white.opacity(isActive ? 0.12 : 0))
        )
        .contentShape(.rect)
      }
      .buttonStyle(.plain)
    }

    private func scrollToActiveLine(
      with proxy: ScrollViewProxy,
      lines: [LyricLine],
      animated: Bool
    ) {
      guard let activeIndex = model.activeLineIndex,
        lines.contains(where: { $0.id == activeIndex })
      else { return }
      if animated && !reduceMotion {
        withAnimation(.easeInOut(duration: 0.25)) {
          proxy.scrollTo(activeIndex, anchor: .center)
        }
      } else {
        proxy.scrollTo(activeIndex, anchor: .center)
      }
    }
  }

  /// Formats a non-negative playback timestamp as `mm:ss` or `h:mm:ss`.
  func formatTimestamp(_ seconds: TimeInterval) -> String {
    let clamped = seconds.isFinite ? Int(min(max(0, seconds), 359_999).rounded(.down)) : 0
    let hours = clamped / 3600
    let minutes = (clamped % 3600) / 60
    let secs = clamped % 60
    if hours > 0 {
      return String(format: "%d:%02d:%02d", hours, minutes, secs)
    }
    return String(format: "%02d:%02d", minutes, secs)
  }
#endif
