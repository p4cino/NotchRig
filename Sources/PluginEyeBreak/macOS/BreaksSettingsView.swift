#if os(macOS)
  import SwiftUI

  struct BreaksSettingsView: View {
    @Bindable var eye: EyeBreakModel
    @Bindable var movement: MovementModel

    var body: some View {
      EyeBreakSettingsView(model: eye)
      MovementSettingsView(model: movement)
    }
  }

  struct MovementSettingsView: View {
    @Bindable var model: MovementModel

    var body: some View {
      Divider()
      Text(L10n.string("Movement reminders"))
        .font(.headline)
      Stepper(
        value: $model.configuration.intervalMinutes,
        in: MovementConfiguration.intervalRange,
        step: 5
      ) {
        Text(L10n.format("Remind every %lld min", model.configuration.intervalMinutes))
      }
      ForEach(MovementKind.allCases, id: \.self) { kind in
        Toggle(kind.label, isOn: kindBinding(kind))
      }

      Toggle(
        L10n.string("Only during working hours"),
        isOn: $model.configuration.workingHours.isEnabled)
      if model.configuration.workingHours.isEnabled {
        DatePicker(
          L10n.string("From"), selection: timeBinding(\.startMinute),
          displayedComponents: .hourAndMinute)
        DatePicker(
          L10n.string("Until"), selection: timeBinding(\.endMinute),
          displayedComponents: .hourAndMinute)
        HStack(spacing: 4) {
          ForEach(orderedWeekdays, id: \.number) { day in
            Toggle(day.symbol, isOn: weekdayBinding(day.number))
              .toggleStyle(.button)
          }
        }
      }

      Text(
        L10n.string(
          "Reminders start only when you press Start, pause on lock, sleep and calls, and nothing is recorded: the schedule lives in memory and only these settings are saved."
        )
      )
      .font(.caption)
      .foregroundStyle(.secondary)
    }

    private var orderedWeekdays: [(number: Int, symbol: String)] {
      let calendar = Calendar.current
      let symbols = calendar.shortStandaloneWeekdaySymbols
      return (0..<7).map { offset in
        let index = (calendar.firstWeekday - 1 + offset) % 7
        return (index + 1, symbols[index])
      }
    }

    private func kindBinding(_ kind: MovementKind) -> Binding<Bool> {
      Binding(
        get: { model.configuration.kinds.contains(kind) },
        set: { isOn in
          if isOn {
            model.configuration.kinds.insert(kind)
          } else if model.configuration.kinds.count > 1 {
            model.configuration.kinds.remove(kind)
          }
        }
      )
    }

    private func weekdayBinding(_ weekday: Int) -> Binding<Bool> {
      Binding(
        get: { model.configuration.workingHours.weekdays.contains(weekday) },
        set: { isOn in
          if isOn {
            model.configuration.workingHours.weekdays.insert(weekday)
          } else if model.configuration.workingHours.weekdays.count > 1 {
            model.configuration.workingHours.weekdays.remove(weekday)
          }
        }
      )
    }

    private func timeBinding(_ keyPath: WritableKeyPath<MovementWorkingHours, Int>)
      -> Binding<Date>
    {
      Binding(
        get: {
          let calendar = Calendar.current
          let minutes = min(model.configuration.workingHours[keyPath: keyPath], 23 * 60 + 59)
          return calendar.date(
            bySettingHour: min(minutes / 60, 23), minute: minutes % 60, second: 0,
            of: Date()) ?? Date()
        },
        set: { date in
          let calendar = Calendar.current
          let minutes =
            calendar.component(.hour, from: date) * 60 + calendar.component(.minute, from: date)
          model.configuration.workingHours[keyPath: keyPath] = minutes
        }
      )
    }
  }
#endif
