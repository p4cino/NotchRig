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
          Button(L10n.string("Take Break Now")) { model.takeBreakNow() }
            .disabled(model.state.isBreakDue)
        }

        HStack(spacing: 16) {
          Label(
            ScreenTimeSummary.formattedDuration(model.activeScreenTimeToday()),
            systemImage: "display"
          )
          Label(
            L10n.format("%lld breaks", model.completedBreaksToday()),
            systemImage: "checkmark.circle")
          Label(
            L10n.format("%lld skipped", model.skippedBreaksToday()),
            systemImage: "forward.end")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
      }
      .padding(4)
    }

    private var statusTitle: String {
      switch model.state {
      case .idle: L10n.string("Eye Break Ready")
      case .working: L10n.string("Looking at Screen")
      case .paused(_, let reasons):
        reasons.sorted { $0.rawValue < $1.rawValue }.first?.label ?? L10n.string("Paused")
      case .breakDue: L10n.string("Look 20 ft Away")
      }
    }

    private var statusSubtitle: String {
      switch model.state {
      case .idle:
        L10n.format(
          "Every %lld min, rest for %llds.", model.configuration.workIntervalMinutes,
          model.configuration.breakDurationSeconds)
      case .working:
        L10n.string("Auto-pauses on lock, sleep, or active calls.")
      case .paused(_, let reasons):
        reasons.map(\.label).sorted().joined(separator: " • ")
      case .breakDue:
        L10n.string("Relax your eyes until the countdown finishes.")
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
        Button(L10n.string("Start")) { model.startTimer() }
          .buttonStyle(.notchProminent)
      case .working:
        Button(L10n.string("Pause")) { model.pauseTimer() }
          .buttonStyle(.notchProminent)
        Button(L10n.string("Stop")) { model.resetTimer() }
      case .paused(_, let reasons):
        if reasons.contains(.user) {
          Button(L10n.string("Resume")) { model.resumeTimer() }
            .buttonStyle(.notchProminent)
        }
        Button(L10n.string("Stop")) { model.resetTimer() }
      case .breakDue:
        Button(L10n.format("Snooze %lldm", model.configuration.snoozeMinutes)) {
          model.snoozeBreak()
        }
        .buttonStyle(.notchProminent)
        Button(L10n.string("Skip")) { model.skipBreak() }
      }
    }

    private func formattedSeconds(_ seconds: TimeInterval) -> String {
      let total = max(0, Int(ceil(seconds)))
      return String(format: "%d:%02d", total / 60, total % 60)
    }
  }
#endif
