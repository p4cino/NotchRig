#if os(macOS)
  import NotchPluginSDK
  import SwiftUI

  /// The planner's tab: the task inbox beside the week, or the notes.
  struct PlannerView: View {
    enum Mode {
      case planner
      case notes
    }

    let model: TasksPlannerModel

    @State private var mode = Mode.planner
    @State private var isQuickAddPresented = false

    var body: some View {
      VStack(alignment: .leading, spacing: 8) {
        header
        content
        if let error = model.lastError ?? model.reminderError {
          Text(error)
            .font(.caption)
            .foregroundStyle(.red)
            .lineLimit(1)
        }
      }
      .onAppear { model.plannerDidAppear() }
      .onDisappear { model.plannerDidDisappear() }
    }

    @ViewBuilder private var content: some View {
      if model.storage == .unavailable {
        VStack(spacing: 8) {
          Text(L10n.string("Couldn't open your tasks."))
          Text(L10n.string("Nothing was deleted."))
            .font(.caption)
            .foregroundStyle(.secondary)
          Button(L10n.string("Try Again"), action: model.retryStorage)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        switch mode {
        case .planner:
          HStack(alignment: .top, spacing: 10) {
            PlannerInboxView(model: model)
              .frame(width: 210)
            PlannerWeekView(model: model)
          }
        case .notes:
          PlannerNotesView(model: model)
        }
      }
    }

    private var header: some View {
      HStack(spacing: 6) {
        modeButton(L10n.string("Planner"), systemImage: "calendar", mode: .planner)
        modeButton(L10n.string("Notes"), systemImage: "note.text", mode: .notes)
        Spacer(minLength: 8)
        if mode == .planner {
          weekNavigation
          calendarButton
        }
        Button(L10n.string("Add"), systemImage: "plus") { isQuickAddPresented = true }
          .labelStyle(.iconOnly)
          .help(mode == .notes ? L10n.string("Add Note") : L10n.string("Add Task"))
          .popover(isPresented: $isQuickAddPresented, arrowEdge: .bottom) {
            let kind: QuickAddKind = mode == .notes ? .note : .task
            QuickAddForm(
              kind: kind,
              submit: { model.submitQuickAdd(kind, text: $0, target: $1) },
              onAccepted: { isQuickAddPresented = false }
            )
            .padding(12)
            .frame(width: 320)
          }
      }
      .controlSize(.small)
    }

    private func modeButton(_ title: String, systemImage: String, mode target: Mode) -> some View {
      Button(title, systemImage: systemImage) { mode = target }
        .buttonStyle(mode == target ? .notchProminent : .notch)
    }

    private var weekNavigation: some View {
      HStack(spacing: 4) {
        Button(
          L10n.string("Previous Week"), systemImage: "chevron.left", action: model.showPreviousWeek
        )
        .labelStyle(.iconOnly)
        Text(PlannerFormat.weekRange(model.week, calendar: model.calendar))
          .font(.caption)
          .monospacedDigit()
          .frame(minWidth: 84)
        Button(L10n.string("Next Week"), systemImage: "chevron.right", action: model.showNextWeek)
          .labelStyle(.iconOnly)
        if model.weekOffset != 0 {
          Button(L10n.string("Today"), action: model.showThisWeek)
        }
      }
    }

    /// The only way to connect the calendar, and the first thing that touches it. Without it the
    /// planner shows tasks alone.
    @ViewBuilder private var calendarButton: some View {
      if model.isCalendarConnected && model.access == .denied {
        Button(
          L10n.string("Calendar Access…"), systemImage: "calendar.badge.exclamationmark",
          action: model.connectCalendar
        )
        .help(L10n.string("Calendar access is off. Open System Settings to allow it."))
      } else if !model.isCalendarConnected || model.access == .undetermined {
        Button(
          L10n.string("Connect Calendar"), systemImage: "calendar.badge.plus",
          action: model.connectCalendar
        )
        .help(L10n.string("Show your calendar events next to your tasks. Events are only read."))
      }
    }
  }

  enum PlannerFormat {
    static func text(
      _ day: PlannerDay,
      calendar: Calendar,
      _ configure: (Date.FormatStyle) -> Date.FormatStyle
    ) -> String {
      let style = Date.FormatStyle(
        date: nil, time: nil, locale: .autoupdatingCurrent, calendar: calendar,
        timeZone: calendar.timeZone)
      return day.start(in: calendar).formatted(configure(style))
    }

    static func weekRange(_ week: PlannerWeek, calendar: Calendar) -> String {
      let first = text(week.days[0], calendar: calendar) { $0.day().month(.abbreviated) }
      let last = text(week.days[PlannerWeek.dayCount - 1], calendar: calendar) {
        $0.day().month(.abbreviated)
      }
      return "\(first) – \(last)"
    }
  }
#endif
