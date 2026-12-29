#if os(macOS)
  import SwiftUI

  /// Playback position with elapsed and remaining time. Dragging seeks on release.
  ///
  /// The position is interpolated from the snapshot, and only while the view is on screen.
  public struct ScrubBar: View {
    public let snapshot: PlaybackSnapshot
    public let spacing: CGFloat
    public let labelFont: Font
    public let onSeek: (TimeInterval) -> Void

    /// Position under the user's finger while dragging.
    @State private var draft: TimeInterval?
    @State private var isEditing = false

    public init(
      snapshot: PlaybackSnapshot,
      spacing: CGFloat = 8,
      labelFont: Font = .caption,
      onSeek: @escaping (TimeInterval) -> Void
    ) {
      self.snapshot = snapshot
      self.spacing = spacing
      self.labelFont = labelFont
      self.onSeek = onSeek
    }

    public var body: some View {
      if let duration = snapshot.track.duration {
        TimelineView(.animation(minimumInterval: 0.25, paused: isStill)) { timeline in
          if let elapsed = draft ?? snapshot.elapsed(at: timeline.date) {
            HStack(spacing: spacing) {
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
        .font(labelFont)
        .foregroundStyle(.secondary)
      }
    }

    private var isStill: Bool {
      !snapshot.isPlaying || draft != nil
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
        Text(L10n.string("Position"))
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
        .font(labelFont.monospacedDigit())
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
