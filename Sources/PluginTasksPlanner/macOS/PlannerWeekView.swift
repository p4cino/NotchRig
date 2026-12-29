#if os(macOS)
  import SwiftUI

  /// Seven days, each a drop target, and the details of the day the user picked.
  struct PlannerWeekView: View {
    let model: TasksPlannerModel

    var body: some View {
      VStack(alignment: .leading, spacing: 6) {
        HStack(spacing: 4) {
          ForEach(model.week.days, id: \.self) { PlannerDayChip(model: model, day: $0) }
        }
        dayDetails(model.shownDay)
      }
    }

    private func dayDetails(_ day: PlannerDay) -> some View {
      let events = model.events(on: day)
      let tasks = model.board.tasks(on: day)
      return VStack(alignment: .leading, spacing: 4) {
        Text(
          PlannerFormat.text(day, calendar: model.calendar) {
            $0.weekday(.wide).day().month(.wide)
          }
        )
        .font(.caption.weight(.semibold))
        ScrollView {
          VStack(alignment: .leading, spacing: 4) {
            if events.isEmpty && tasks.isEmpty {
              Text(L10n.string("Nothing planned. Drag a task here."))
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            ForEach(events) { eventRow($0) }
            ForEach(tasks) { PlannerTaskRow(model: model, task: $0) }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.never)
      }
      .padding(6)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .background(.white.opacity(0.05), in: .rect(cornerRadius: 10))
    }

    /// Events are context only: no checkbox, no menu, not draggable.
    private func eventRow(_ event: PlannerEvent) -> some View {
      HStack(spacing: 6) {
        Image(systemName: "calendar")
          .foregroundStyle(.secondary)
        if let time = event.timeText(in: model.calendar) {
          Text(time)
            .monospacedDigit()
            .foregroundStyle(.secondary)
        } else {
          Text(L10n.string("All day"))
            .foregroundStyle(.secondary)
        }
        Text(event.title)
          .lineLimit(1)
        Spacer(minLength: 0)
      }
      .font(.caption)
    }
  }

  private struct PlannerDayChip: View {
    let model: TasksPlannerModel
    let day: PlannerDay

    @State private var isTargeted = false

    var body: some View {
      let isToday = day == model.today
      let isSelected = day == model.shownDay
      let taskCount = model.board.openCount(on: day)
      let eventCount = model.events(on: day).count
      Button {
        model.select(day)
      } label: {
        VStack(spacing: 1) {
          Text(PlannerFormat.text(day, calendar: model.calendar) { $0.weekday(.abbreviated) })
            .font(.caption2)
            .foregroundStyle(.secondary)
          Text(PlannerFormat.text(day, calendar: model.calendar) { $0.day() })
            .font(.callout.weight(.semibold))
            .foregroundStyle(isToday ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
          HStack(spacing: 3) {
            Label("\(taskCount)", systemImage: "checklist")
              .opacity(taskCount > 0 ? 1 : 0)
            Image(systemName: "calendar")
              .opacity(eventCount > 0 ? 1 : 0)
          }
          .font(.system(size: 9))
          .labelStyle(.titleAndIcon)
          .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
        .background(background(isSelected: isSelected), in: .rect(cornerRadius: 8))
        .contentShape(.rect)
      }
      .buttonStyle(.plain)
      .accessibilityLabel(
        PlannerFormat.text(day, calendar: model.calendar) { $0.weekday(.wide).day().month(.wide) }
      )
      .dropDestination(for: TaskDragItem.self) { items, _ in
        model.drop(items, on: day)
      } isTargeted: {
        isTargeted = $0
      }
    }

    private func background(isSelected: Bool) -> AnyShapeStyle {
      if isTargeted { return AnyShapeStyle(.tint.opacity(0.45)) }
      return AnyShapeStyle(.white.opacity(isSelected ? 0.16 : 0.06))
    }
  }
#endif
