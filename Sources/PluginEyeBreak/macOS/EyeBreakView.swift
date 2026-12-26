#if os(macOS)
  import NotchPluginSDK
  import SwiftUI

  struct EyeBreakView: View {
    @Bindable var model: EyeBreakModel

    var body: some View {
      VStack(alignment: .leading, spacing: 10) {
        HStack {
          Image(systemName: model.state.isBreakDue ? "eyes" : "eye")
            .font(.title2)
            .foregroundStyle(model.state.isBreakDue ? .green : .primary)
          VStack(alignment: .leading, spacing: 2) {
            Text(statusTitle)
              .font(.headline)
            Text(statusSubtitle)
              .font(.caption)
              .foregroundStyle(.secondary)
          }
          Spacer()
          stateDisplay
        }
        .notchCard()

        HStack(spacing: 8) {
          controlButtons
          Spacer()
          Button("Take Break Now") { model.takeBreakNow() }
            .disabled(model.state.isBreakDue)
        }

        HStack(spacing: 16) {
          Label(
            ScreenTimeSummary.formattedDuration(model.activeScreenTimeToday()),
            systemImage: "display"
          )
          Label("\(model.screenTime.completedBreaks) breaks", systemImage: "checkmark.circle")
          Label("\(model.screenTime.skippedBreaks) skipped", systemImage: "forward.end")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
      }
      .padding(4)
    }

    private var statusTitle: String {
      switch model.state {
      case .idle: "Eye Break Ready"
      case .working: "Looking at Screen"
      case .paused(_, let reasons):
        reasons.sorted { $0.rawValue < $1.rawValue }.first?.label ?? "Paused"
      case .breakDue: "Look 20 ft Away"
      }
    }

    private var statusSubtitle: String {
      switch model.state {
      case .idle:
        "Every \(model.configuration.workIntervalMinutes) min, rest for \(model.configuration.breakDurationSeconds)s."
      case .working:
        "Auto-pauses on lock, sleep, or active calls."
      case .paused(_, let reasons):
        reasons.map(\.label).sorted().joined(separator: " • ")
      case .breakDue:
        "Relax your eyes until the countdown finishes."
      }
    }

    @ViewBuilder
    private var stateDisplay: some View {
      switch model.state {
      case .working(_, let nextBreakAt):
        Text(timerInterval: Date()...max(Date(), nextBreakAt), countsDown: true)
          .font(.title3.monospacedDigit())
      case .breakDue(_, let endsAt):
        Text(timerInterval: Date()...max(Date(), endsAt), countsDown: true)
          .font(.title3.monospacedDigit())
          .foregroundStyle(.green)
      case .paused(let remaining, _):
        Text(formattedSeconds(remaining))
          .font(.title3.monospacedDigit())
          .foregroundStyle(.secondary)
      case .idle:
        EmptyView()
      }
    }

    @ViewBuilder
    private var controlButtons: some View {
      switch model.state {
      case .idle:
        Button("Start") { model.startTimer() }
          .buttonStyle(.notchProminent)
      case .working:
        Button("Pause") { model.pauseTimer() }
          .buttonStyle(.notchProminent)
        Button("Stop") { model.resetTimer() }
      case .paused(_, let reasons):
        if reasons.contains(.user) {
          Button("Resume") { model.resumeTimer() }
            .buttonStyle(.notchProminent)
        }
        Button("Stop") { model.resetTimer() }
      case .breakDue:
        Button("Snooze \(model.configuration.snoozeMinutes)m") { model.snoozeBreak() }
          .buttonStyle(.notchProminent)
        Button("Skip") { model.skipBreak() }
      }
    }

    private func formattedSeconds(_ seconds: TimeInterval) -> String {
      let total = max(0, Int(ceil(seconds)))
      return String(format: "%d:%02d", total / 60, total % 60)
    }
  }
#endif
