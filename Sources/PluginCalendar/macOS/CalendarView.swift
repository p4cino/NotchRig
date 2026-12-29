#if os(macOS)
  import NotchPluginSDK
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
        Picker(L10n.string("Layout"), selection: $model.preferences.layout) {
          Text(L10n.string("Day")).tag(CalendarPreferences.Layout.day)
          Text(L10n.string("Week")).tag(CalendarPreferences.Layout.week)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
        // Inline rather than a menu: the pointer would leave the notch and collapse it.
        Toggle(
          L10n.string("Choose Calendars"), systemImage: "line.3.horizontal.decrease",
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
            .buttonStyle(.notchProminent)
        }
      } else {
        Text(L10n.string("No upcoming meetings"))
          .foregroundStyle(.secondary)
      }
    }

    @ViewBuilder private func timing(of event: CalendarEvent) -> some View {
      if event.start <= model.agenda.date {
        Text(L10n.format("Now, until %@", event.end.formatted(date: .omitted, time: .shortened)))
      } else if model.agenda.isUpcomingImminent {
        HStack(spacing: 0) {
          Text(L10n.string("Starts in") + " ")
          Text(timerInterval: event.start - model.preferences.leadTime...event.start)
        }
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
            ? L10n.string("Calendar access is turned off for Notch Hub.")
            : L10n.string("See your next meeting here and join it with one click.")
        )
        .foregroundStyle(.secondary)
        Button(
          model.access == .denied
            ? L10n.string("Open System Settings") : L10n.string("Connect Calendar"),
          systemImage: "calendar",
          action: model.connect
        )
        .buttonStyle(.notchProminent)
      }
    }
  }

  /// Renders nothing for an event that has no join link or is over.
  struct JoinButton: View {
    let model: CalendarModel
    let event: CalendarEvent

    var body: some View {
      if let link = event.link, event.end > model.agenda.date {
        Button(L10n.string("Join"), systemImage: "video") { model.join(event) }
          .help(L10n.format("Join with %@", link.provider.displayName))
          .accessibilityLabel(
            L10n.format("Join %1$@ with %2$@", event.title, link.provider.displayName))
      }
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
