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
      case .idle: "Movement Reminders"
      case .waiting: "Next Reminder"
      case .paused(_, let reasons):
        reasons.sorted { $0.rawValue < $1.rawValue }.first?.label ?? "Paused"
      case .due(let prompt, _, _): prompt.text
      }
    }

    private var statusSubtitle: String {
      switch model.state {
      case .idle:
        "Every \(model.configuration.intervalMinutes) min: stand, stretch, walk, drink water."
      case .waiting:
        "Pauses on lock, sleep and calls."
      case .paused(_, let reasons):
        reasons.map(\.label).sorted().joined(separator: " • ")
      case .due:
        "Done, or snooze for 5 or 10 minutes."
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
        Button("Start") { model.startReminders() }
          .buttonStyle(.notchProminent)
      case .waiting:
        Button("Pause") { model.pauseReminders() }
          .buttonStyle(.notchProminent)
        Button("Stop") { model.stopReminders() }
        Button("Remind Now") { model.remindNow() }
      case .paused:
        if model.isUserPaused {
          Button("Resume") { model.resumeReminders() }
            .buttonStyle(.notchProminent)
        }
        Button("Stop") { model.stopReminders() }
      case .due:
        Button("Done") { model.markDone() }
          .buttonStyle(.notchProminent)
        ForEach(MovementConfiguration.snoozeOptions, id: \.self) { minutes in
          Button("Snooze \(minutes)m") { model.snooze(minutes: minutes) }
        }
      }
    }
  }
#endif
