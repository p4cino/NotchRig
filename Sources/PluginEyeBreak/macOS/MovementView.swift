#if os(macOS)
  import NotchPluginSDK
  import SwiftUI

  struct MovementView: View {
    @Bindable var model: MovementModel

    var body: some View {
      VStack(alignment: .leading, spacing: 10) {
        HStack {
          Image(systemName: icon)
            .font(.title2)
            .foregroundStyle(model.state.isDue ? .green : .primary)
          VStack(alignment: .leading, spacing: 2) {
            Text(statusTitle)
              .font(.headline)
            Text(statusSubtitle)
              .font(.caption)
              .foregroundStyle(.secondary)
              .lineLimit(2)
          }
          Spacer(minLength: 0)
          stateDisplay
        }
        .notchCard()

        HStack(spacing: 8) {
          controlButtons
          Spacer(minLength: 0)
        }
      }
      .padding(4)
    }

    private var icon: String {
      if case .due(let prompt, _, _) = model.state { return prompt.systemImage }
      return "figure.walk"
    }

    private var statusTitle: String {
      switch model.state {
      case .idle: L10n.string("Movement Reminders")
      case .waiting: L10n.string("Next Reminder")
      case .paused(_, let reasons):
        reasons.sorted { $0.rawValue < $1.rawValue }.first?.label ?? L10n.string("Paused")
      case .due(let prompt, _, _): prompt.text
      }
    }

    private var statusSubtitle: String {
      switch model.state {
      case .idle:
        L10n.format(
          "Every %lld min: stand, stretch, walk, drink water.",
          model.configuration.intervalMinutes)
      case .waiting:
        L10n.string("Pauses on lock, sleep and calls.")
      case .paused(_, let reasons):
        reasons.map(\.label).sorted().joined(separator: " • ")
      case .due:
        L10n.string("Done, or snooze for 5 or 10 minutes.")
      }
    }

    @ViewBuilder
    private var stateDisplay: some View {
      switch model.state {
      case .waiting(let nextAt):
        if Calendar.current.isDateInToday(nextAt) {
          Text(timerInterval: Date()...max(Date(), nextAt), countsDown: true)
            .font(.title3.monospacedDigit())
        } else {
          Text(nextAt, format: .dateTime.weekday(.abbreviated).hour().minute())
            .font(.callout.monospacedDigit())
        }
      case .paused(let remaining, _):
        Text(String(format: "%d:%02d", Int(remaining) / 60, Int(remaining) % 60))
          .font(.title3.monospacedDigit())
          .foregroundStyle(.secondary)
      case .idle, .due:
        EmptyView()
      }
    }

    @ViewBuilder
    private var controlButtons: some View {
      switch model.state {
      case .idle:
        Button(L10n.string("Start")) { model.startReminders() }
          .buttonStyle(.notchProminent)
      case .waiting:
        Button(L10n.string("Pause")) { model.pauseReminders() }
          .buttonStyle(.notchProminent)
        Button(L10n.string("Stop")) { model.stopReminders() }
        Button(L10n.string("Remind Now")) { model.remindNow() }
      case .paused:
        if model.isUserPaused {
          Button(L10n.string("Resume")) { model.resumeReminders() }
            .buttonStyle(.notchProminent)
        }
        Button(L10n.string("Stop")) { model.stopReminders() }
      case .due:
        Button(L10n.string("Done")) { model.markDone() }
          .buttonStyle(.notchProminent)
        ForEach(MovementConfiguration.snoozeOptions, id: \.self) { minutes in
          Button(L10n.format("Snooze %lldm", minutes)) { model.snooze(minutes: minutes) }
        }
      }
    }
  }
#endif
