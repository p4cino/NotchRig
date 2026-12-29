#if os(macOS)
  import NotchPluginSDK
  import SwiftUI

  struct TimersView: View {
    let model: TimersModel

    var body: some View {
      HStack(spacing: 12) {
        sessionCard
        stopwatchCard
      }
    }

    @ViewBuilder private var sessionCard: some View {
      if let session = model.session {
        TimerCard(title: session.title, systemImage: session.systemImage) {
          countdownText(session.countdown)
        } controls: {
          pauseButton(isPaused: session.countdown.isPaused, action: model.toggleSessionPause)
          Group {
            if case .pomodoro = session.kind {
              Button(L10n.string("Skip"), systemImage: "forward.end.fill", action: model.skipPhase)
                .help(L10n.string("Skip"))
            }
            Button(L10n.string("Cancel"), systemImage: "xmark", action: model.cancelSession)
              .help(L10n.string("Cancel"))
          }
          .labelStyle(.iconOnly)
        }
      } else {
        TimerCard(title: L10n.string("Focus"), systemImage: "timer") {
          idleText(TimeInterval(model.configuration.focusMinutes * 60))
        } controls: {
          Button(L10n.string("Start"), systemImage: "play.fill", action: model.startFocus)
            .buttonStyle(.notchProminent)
          Button(L10n.string("Pomodoro"), systemImage: "repeat", action: model.startPomodoro)
        }
      }
    }

    @ViewBuilder private var stopwatchCard: some View {
      if let stopwatch = model.stopwatch {
        TimerCard(
          title: L10n.string("Stopwatch"), systemImage: "stopwatch", detail: lapText(stopwatch)
        ) {
          stopwatchText(stopwatch)
        } controls: {
          pauseButton(isPaused: stopwatch.isPaused, action: model.toggleStopwatchPause)
          Group {
            Button(L10n.string("Lap"), systemImage: "flag.fill", action: model.recordLap)
              .disabled(stopwatch.isPaused)
              .help(L10n.string("Lap"))
            Button(
              L10n.string("Reset"), systemImage: "arrow.counterclockwise",
              action: model.resetStopwatch
            )
            .help(L10n.string("Reset"))
          }
          .labelStyle(.iconOnly)
        }
      } else {
        TimerCard(title: L10n.string("Stopwatch"), systemImage: "stopwatch") {
          idleText(0)
        } controls: {
          Button(L10n.string("Start"), systemImage: "play.fill", action: model.startStopwatch)
            .buttonStyle(.notchProminent)
        }
      }
    }

    private func lapText(_ stopwatch: Stopwatch) -> String? {
      stopwatch.laps.last.map {
        L10n.format("Lap %1$lld: %2$@", stopwatch.laps.count, TimeFormat.clock($0))
      }
    }

    private func pauseButton(isPaused: Bool, action: @escaping () -> Void) -> some View {
      Button(
        isPaused ? L10n.string("Resume") : L10n.string("Pause"),
        systemImage: isPaused ? "play.fill" : "pause.fill",
        action: action
      )
      .buttonStyle(.notchProminent)
    }

    private func idleText(_ interval: TimeInterval) -> some View {
      Text(TimeFormat.clock(interval))
        .foregroundStyle(.secondary)
    }

    @ViewBuilder private func countdownText(_ countdown: Countdown) -> some View {
      switch countdown.phase {
      case .running(let endsAt):
        Text(timerInterval: endsAt.addingTimeInterval(-countdown.duration)...endsAt)
      case .paused(let remaining):
        Text(TimeFormat.clock(remaining))
          .foregroundStyle(.secondary)
      }
    }

    @ViewBuilder private func stopwatchText(_ stopwatch: Stopwatch) -> some View {
      switch stopwatch.phase {
      case .running(let since):
        Text(timerInterval: since...Date.distantFuture, countsDown: false)
      case .paused(let elapsed):
        Text(TimeFormat.clock(elapsed))
          .foregroundStyle(.secondary)
      }
    }
  }

  /// A title, a large time and a row of buttons.
  private struct TimerCard<Time: View, Controls: View>: View {
    let title: String
    let systemImage: String
    var detail: String?
    @ViewBuilder let time: Time
    @ViewBuilder let controls: Controls

    var body: some View {
      VStack(alignment: .leading, spacing: 0) {
        HStack {
          Label(title, systemImage: systemImage)
            .font(.caption.weight(.semibold))
          Spacer(minLength: 8)
          if let detail {
            Text(detail)
              .font(.caption.monospacedDigit())
          }
        }
        .foregroundStyle(.secondary)
        // Symbols differ in height, and the times of both cards must line up.
        .frame(height: 16)
        Spacer(minLength: 4)
        time
          .font(.system(size: 40, weight: .medium, design: .rounded).monospacedDigit())
          .minimumScaleFactor(0.6)
        Spacer(minLength: 4)
        HStack(spacing: 8) { controls }
      }
      .lineLimit(1)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
      .notchCard()
    }
  }
#endif
