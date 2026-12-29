#if os(macOS)
  import NotchPluginSDK
  import SwiftUI

  struct SystemHUDView: View {
    let model: SystemHUDModel

    var body: some View {
      VStack(spacing: 8) {
        ForEach(SystemHUDChannel.allCases) { channel in
          ChannelRow(channel: channel, state: model.state(for: channel), model: model)
        }
      }
    }
  }

  private struct ChannelRow: View {
    let channel: SystemHUDChannel
    let state: ChannelState
    let model: SystemHUDModel

    var body: some View {
      HStack(spacing: 10) {
        Image(systemName: state.systemImage(for: channel))
          .font(.callout.weight(.semibold))
          .foregroundStyle(state.isAvailable ? .primary : .tertiary)
          .frame(width: 20)

        Text(channel.title)
          .font(.callout.weight(.medium))
          .lineLimit(1)
          .foregroundStyle(state.isAvailable ? .primary : .secondary)
          .frame(width: 72, alignment: .leading)

        SegmentedLevelBar(
          filledSegments: state.isAvailable ? state.stepIndex : 0,
          isDimmed: !state.isAvailable || state.isMuted,
          isInteractive: state.isWritable
        ) { level in
          model.setLevel(level, for: channel)
        }
        .accessibilityLabel(channel.title)
        .accessibilityValue(statusText)

        Text(statusText)
          .font(.caption.monospacedDigit())
          .foregroundStyle(state.isAvailable && !state.isMuted ? .secondary : .tertiary)
          .lineLimit(1)
          .frame(width: 68, alignment: .trailing)

        controls
          .controlSize(.small)
          .labelStyle(.iconOnly)
      }
      .notchCard()
    }

    private var statusText: String {
      if !state.isAvailable {
        L10n.string("Unavailable")
      } else if state.isMuted {
        L10n.string("Muted")
      } else if !state.isWritable {
        L10n.string("Read-only")
      } else {
        "\(state.percentage)%"
      }
    }

    @ViewBuilder private var controls: some View {
      if state.isWritable {
        HStack(spacing: 4) {
          if channel == .volume {
            Button(
              state.isMuted ? L10n.string("Unmute") : L10n.string("Mute"),
              systemImage: state.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
              action: model.toggleMute
            )
            .help(state.isMuted ? L10n.string("Unmute Volume") : L10n.string("Mute Volume"))
          }
          Button(L10n.string("Decrease"), systemImage: "minus") {
            model.step(-SystemHUDModel.stepSize, for: channel)
          }
          .help(L10n.format("Decrease %@", channel.title))
          Button(L10n.string("Increase"), systemImage: "plus") {
            model.step(SystemHUDModel.stepSize, for: channel)
          }
          .help(L10n.format("Increase %@", channel.title))
        }
      }
    }
  }

  private struct SegmentedLevelBar: View {
    private static let segmentCount = 16

    let filledSegments: Int
    let isDimmed: Bool
    let isInteractive: Bool
    let onSelectLevel: (Double) -> Void

    var body: some View {
      GeometryReader { proxy in
        HStack(spacing: 3) {
          ForEach(0..<Self.segmentCount, id: \.self) { index in
            Capsule()
              .fill(segmentColor(isFilled: index < filledSegments))
              .frame(maxWidth: .infinity, maxHeight: .infinity)
          }
        }
        .contentShape(.rect)
        .gesture(
          DragGesture(minimumDistance: 0)
            .onChanged { value in
              guard isInteractive, proxy.size.width > 0 else { return }
              let ratio = value.location.x / proxy.size.width
              onSelectLevel(ChannelState.clamp(Double(ratio)))
            }
        )
      }
      .frame(height: 10)
    }

    private func segmentColor(isFilled: Bool) -> Color {
      guard isFilled else { return .white.opacity(0.14) }
      return isDimmed ? .white.opacity(0.35) : .white
    }
  }
#endif
