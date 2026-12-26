#if os(macOS)
  import SwiftUI

  struct TimersView: View {
    let model: TimersModel

    var body: some View {
      HStack(spacing: 24) {
        sessionColumn
        Divider()
        stopwatchColumn
      }
    }

    private var sessionColumn: some View {
      VStack(spacing: 10) {
        if let session = model.session {
          Label(session.title, systemImage: session.systemImage)
          countdownText(session.countdown)
            .font(.largeTitle.monospacedDigit())
          HStack {
            pauseButton(isPaused: session.countdown.isPaused, action: model.toggleSessionPause)
            if case .pomodoro = session.kind {
              Button("Skip", systemImage: "forward.end", action: model.skipPhase)
            }
            Button("Cancel", systemImage: "xmark", action: model.cancelSession)
          }
          .labelStyle(.iconOnly)
        } else {
          Label("Focus", systemImage: "timer")
          HStack {
            Button("\(model.configuration.focusMinutes) min", action: model.startFocus)
            Button("Pomodoro", action: model.startPomodoro)
          }
        }
      }
      .frame(maxWidth: .infinity)
    }

    private var stopwatchColumn: some View {
      VStack(spacing: 10) {
        Label("Stopwatch", systemImage: "stopwatch")
        if let stopwatch = model.stopwatch {
          stopwatchText(stopwatch)
            .font(.largeTitle.monospacedDigit())
          HStack {
            pauseButton(isPaused: stopwatch.isPaused, action: model.toggleStopwatchPause)
            Button("Lap", systemImage: "flag", action: model.recordLap)
              .disabled(stopwatch.isPaused)
            Button("Reset", systemImage: "arrow.counterclockwise", action: model.resetStopwatch)
          }
          .labelStyle(.iconOnly)
          if let lap = stopwatch.laps.last {
            Text("Lap \(stopwatch.laps.count): \(TimeFormat.clock(lap))")
              .font(.caption.monospacedDigit())
              .foregroundStyle(.secondary)
          }
        } else {
          Button("Start", action: model.startStopwatch)
        }
      }
      .frame(maxWidth: .infinity)
    }

    private func pauseButton(isPaused: Bool, action: @escaping () -> Void) -> some View {
      Button(
        isPaused ? "Resume" : "Pause", systemImage: isPaused ? "play" : "pause", action: action)
    }

    @ViewBuilder private func countdownText(_ countdown: Countdown) -> some View {
      switch countdown.phase {
      case .running(let endsAt):
        Text(timerInterval: endsAt.addingTimeInterval(-countdown.duration)...endsAt)
      case .paused(let remaining):
        Text(TimeFormat.clock(remaining))
      }
    }

    @ViewBuilder private func stopwatchText(_ stopwatch: Stopwatch) -> some View {
      switch stopwatch.phase {
      case .running(let since):
        Text(timerInterval: since...Date.distantFuture, countsDown: false)
      case .paused(let elapsed):
        Text(TimeFormat.clock(elapsed))
      }
    }
  }
#endif
