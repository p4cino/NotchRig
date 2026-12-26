#if os(macOS)
  import SwiftUI

  /// The calendar's tab in the expanded notch.
  struct CalendarView: View {
    @Bindable var model: CalendarModel

    @State private var isChoosingCalendars = false
    /// Day picked in the week view, or `nil` for today.
    @State private var selectedDay: DaySchedule.ID?

    var body: some View {
      Group {
        if model.access == .granted {
          VStack(spacing: 8) {
            header
            Divider()
            content
              .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
          }
        } else {
          CalendarAccessView(model: model)
        }
      }
      .onAppear(perform: model.checkAccess)
    }

    private var header: some View {
      HStack {
        NextMeetingView(model: model)
          .frame(maxWidth: .infinity, alignment: .leading)
        Picker("Layout", selection: $model.preferences.layout) {
          Text("Day").tag(CalendarPreferences.Layout.day)
          Text("Week").tag(CalendarPreferences.Layout.week)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
        // Inline rather than a menu: the pointer would leave the notch and collapse it.
        Toggle(
          "Choose Calendars", systemImage: "line.3.horizontal.decrease",
          isOn: $isChoosingCalendars
        )
        .toggleStyle(.button)
        .labelStyle(.iconOnly)
      }
      .controlSize(.small)
    }

    @ViewBuilder private var content: some View {
      if isChoosingCalendars {
        ScrollView {
          VStack(alignment: .leading) {
            CalendarToggles(model: model)
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }
      } else {
        switch model.preferences.layout {
        case .day:
          if let day = model.days.first(where: { $0.id == selectedDay }) ?? model.days.first {
            DayView(model: model, day: day)
          }
        case .week:
          WeekView(model: model) { day in
            selectedDay = day.id
            model.preferences.layout = .day
          }
        }
      }
    }
  }

  private struct NextMeetingView: View {
    let model: CalendarModel

    var body: some View {
      if let event = model.agenda.featured {
        HStack {
          VStack(alignment: .leading, spacing: 0) {
            Text(event.title)
              .font(.headline)
              .lineLimit(1)
            timing(of: event)
              .font(.caption.monospacedDigit())
              .foregroundStyle(.secondary)
          }
          JoinButton(model: model, event: event)
            .buttonStyle(JoinButtonStyle())
        }
      } else {
        Text("No upcoming meetings")
          .foregroundStyle(.secondary)
      }
    }

    private func timing(of event: CalendarEvent) -> Text {
      if event.start <= model.agenda.date {
        Text("Now, until \(event.end, format: .dateTime.hour().minute())")
      } else if model.agenda.isUpcomingImminent {
        Text(
          "Starts in \(Text(timerInterval: event.start - model.preferences.leadTime...event.start))"
        )
      } else {
        Text(event.start, format: .dateTime.weekday(.wide).hour().minute())
      }
    }
  }

  /// Explains why the calendar is empty and offers the way out.
  struct CalendarAccessView: View {
    let model: CalendarModel

    var body: some View {
      VStack(spacing: 10) {
        Text(
          model.access == .denied
            ? "Calendar access is turned off for Notch Hub."
            : "See your next meeting here and join it with one click."
        )
        .foregroundStyle(.secondary)
        Button(
          model.access == .denied ? "Open System Settings" : "Connect Calendar",
          systemImage: "calendar",
          action: model.connect
        )
      }
    }
  }

  /// Renders nothing for an event that has no join link or is over.
  struct JoinButton: View {
    let model: CalendarModel
    let event: CalendarEvent

    var body: some View {
      if let link = event.link, event.end > model.agenda.date {
        Button("Join", systemImage: "video") { model.join(event) }
          .help("Join with \(link.provider.displayName)")
          .accessibilityLabel("Join \(event.title) with \(link.provider.displayName)")
      }
    }
  }

  /// Keeps its color in the notch, which is not a key window and would gray out a system style.
  struct JoinButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
      configuration.label
        .font(.callout.bold())
        .foregroundStyle(.white)
        .padding(.horizontal, 8)
        .padding(.vertical, 2)
        .background(.tint, in: .capsule)
        .opacity(configuration.isPressed ? 0.7 : 1)
        .contentShape(.capsule)
    }
  }

  struct CalendarToggles: View {
    let model: CalendarModel

    var body: some View {
      ForEach(model.calendars) { calendar in
        Toggle(isOn: isVisible(calendar)) {
          HStack(spacing: 6) {
            CalendarDot(color: calendar.color)
            Text(calendar.title)
            Text(calendar.account)
              .foregroundStyle(.secondary)
          }
        }
      }
    }

    private func isVisible(_ calendar: CalendarInfo) -> Binding<Bool> {
      Binding {
        model.isVisible(calendar)
      } set: {
        model.setVisible($0, calendar)
      }
    }
  }

  struct CalendarDot: View {
    let color: CalendarInfo.Color?

    var body: some View {
      Circle()
        .fill(color.map { Color(red: $0.red, green: $0.green, blue: $0.blue) } ?? .secondary)
        .frame(width: 7, height: 7)
        .accessibilityHidden(true)
    }
  }
#endif
