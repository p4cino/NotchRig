#if os(macOS)
  import NotchPluginSDK
  import SwiftUI

  /// Lists one day's events.
  struct DayView: View {
    let model: CalendarModel
    let day: DaySchedule

    var body: some View {
      VStack(alignment: .leading, spacing: 4) {
        Text(day.date, format: .dateTime.weekday(.wide).day().month(.wide))
          .font(.caption)
          .foregroundStyle(.secondary)
        if day.events.isEmpty {
          Text(L10n.string("No events"))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
          ScrollView {
            LazyVStack(spacing: 4) {
              ForEach(day.events) { row(for: $0) }
            }
          }
        }
      }
    }

    private func row(for event: CalendarEvent) -> some View {
      HStack {
        CalendarDot(color: model.color(of: event))
        EventTime(event: event)
          .foregroundStyle(.secondary)
          .frame(width: 110, alignment: .leading)
        Text(event.title)
          .lineLimit(1)
        Spacer()
        JoinButton(model: model, event: event)
          .controlSize(.small)
          .buttonStyle(.notchProminent)
      }
      .opacity(event.end > model.agenda.date ? 1 : 0.5)
    }
  }

  /// Shows seven days side by side, starting today.
  struct WeekView: View {
    let model: CalendarModel
    let openDay: (DaySchedule) -> Void

    var body: some View {
      ScrollView {
        HStack(alignment: .top, spacing: 6) {
          ForEach(model.days) { day in
            VStack(alignment: .leading, spacing: 4) {
              Button {
                openDay(day)
              } label: {
                Text(day.date, format: .dateTime.weekday(.abbreviated).day())
                  .font(.caption.bold())
                  .frame(maxWidth: .infinity, alignment: .leading)
                  .contentShape(.rect)
              }
              .foregroundStyle(day.id == model.days.first?.id ? .primary : .secondary)
              ForEach(day.events) { cell(for: $0) }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
          }
        }
        .buttonStyle(.plain)
      }
    }

    private func cell(for event: CalendarEvent) -> some View {
      VStack(alignment: .leading, spacing: 0) {
        HStack(spacing: 3) {
          CalendarDot(color: model.color(of: event))
          if event.isAllDay {
            Text(L10n.string("All day"))
          } else {
            Text(event.start, format: .dateTime.hour(.defaultDigits(amPM: .narrow)).minute())
              .lineLimit(1)
              .minimumScaleFactor(0.8)
          }
          Spacer(minLength: 0)
          JoinButton(model: model, event: event)
            .labelStyle(.iconOnly)
            .foregroundStyle(.tint)
        }
        .foregroundStyle(.secondary)
        Text(event.title)
          .lineLimit(1)
          .help(event.title)
      }
      .font(.caption2)
      .opacity(event.end > model.agenda.date ? 1 : 0.5)
    }
  }

  private struct EventTime: View {
    let event: CalendarEvent

    var body: some View {
      if event.isAllDay {
        Text(L10n.string("All day"))
      } else {
        Text(event.start..<event.end, format: .interval.hour().minute())
          .lineLimit(1)
      }
    }
  }

  extension CalendarModel {
    fileprivate func color(of event: CalendarEvent) -> CalendarInfo.Color? {
      calendars.first { $0.id == event.calendarID }?.color
    }
  }
#endif
