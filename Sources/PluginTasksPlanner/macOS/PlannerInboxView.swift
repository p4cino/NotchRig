#if os(macOS)
  import SwiftUI

  /// Tasks that are overdue or not yet scheduled. Dropping a task here puts it back in the inbox.
  struct PlannerInboxView: View {
    let model: TasksPlannerModel

    @State private var isTargeted = false
    @State private var showsDone = false

    var body: some View {
      let board = model.board
      ScrollView {
        VStack(alignment: .leading, spacing: 4) {
          if !board.overdue.isEmpty {
            section("Overdue", tint: .red)
            ForEach(board.overdue) { PlannerTaskRow(model: model, task: $0) }
          }
          section("Inbox", tint: .secondary)
          if board.inbox.isEmpty {
            Text("Nothing waiting. Add a task with +, or from the Command Palette.")
              .font(.caption)
              .foregroundStyle(.secondary)
          }
          ForEach(board.inbox) { PlannerTaskRow(model: model, task: $0) }
          doneSection(board.doneInbox)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .scrollIndicators(.never)
      .padding(6)
      .background(
        isTargeted ? AnyShapeStyle(.tint.opacity(0.25)) : AnyShapeStyle(.white.opacity(0.05)),
        in: .rect(cornerRadius: 10)
      )
      .dropDestination(for: TaskDragItem.self) { items, _ in
        model.drop(items, on: nil)
      } isTargeted: {
        isTargeted = $0
      }
    }

    private func section(_ title: String, tint: some ShapeStyle) -> some View {
      Text(title)
        .font(.caption.weight(.semibold))
        .foregroundStyle(tint)
        .padding(.top, 2)
    }

    @ViewBuilder private func doneSection(_ done: [PlannerTask]) -> some View {
      if !done.isEmpty {
        HStack {
          Button(showsDone ? "Hide Done" : "Done (\(done.count))") { showsDone.toggle() }
            .buttonStyle(.plain)
            .font(.caption)
            .foregroundStyle(.secondary)
          Spacer()
          if showsDone {
            Button("Clear Done") { model.attempt(model.clearDoneInbox) }
              .buttonStyle(.plain)
              .font(.caption)
              .foregroundStyle(.secondary)
          }
        }
        .padding(.top, 4)
        if showsDone {
          ForEach(done) { PlannerTaskRow(model: model, task: $0) }
        }
      }
    }
  }

  /// One task: a checkbox, the title, and a context menu. Drag it onto a day to schedule it.
  struct PlannerTaskRow: View {
    let model: TasksPlannerModel
    let task: PlannerTask

    @State private var isRenaming = false

    var body: some View {
      HStack(spacing: 6) {
        Button(
          task.isDone ? "Reopen" : "Complete",
          systemImage: task.isDone ? "checkmark.circle.fill" : "circle"
        ) {
          model.attempt { try model.setDone(task.id, !task.isDone) }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.plain)
        .foregroundStyle(task.isDone ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
        Text(task.title)
          .font(.callout)
          .strikethrough(task.isDone)
          .foregroundStyle(task.isDone ? .secondary : .primary)
          .lineLimit(2)
        Spacer(minLength: 0)
      }
      .contentShape(.rect)
      .draggable(TaskDragItem(id: task.id))
      .contextMenu { menu }
      .popover(isPresented: $isRenaming, arrowEdge: .bottom) {
        TextEditForm(
          initialText: task.title,
          onSave: { text in model.reason { try model.rename(task.id, to: text) } },
          onDone: { isRenaming = false }
        )
        .padding(12)
        .frame(width: 300)
      }
    }

    /// The same scheduling as a drag, for keyboard and VoiceOver users.
    @ViewBuilder private var menu: some View {
      Menu("Schedule") {
        Button("Inbox") { schedule(nil) }
          .disabled(task.scheduledDay == nil)
        Divider()
        ForEach(model.week.days, id: \.self) { day in
          Button(
            PlannerFormat.text(day, calendar: model.calendar) {
              $0.weekday(.wide).day().month(.abbreviated)
            }
          ) { schedule(day) }
          .disabled(task.scheduledDay == day)
        }
      }
      Button("Rename…") { isRenaming = true }
      Button("Move to Top") { model.attempt { try model.moveToTop(task.id) } }
      Divider()
      Button("Delete", role: .destructive) { model.attempt { try model.deleteTask(task.id) } }
    }

    private func schedule(_ day: PlannerDay?) {
      model.attempt { try model.schedule(task.id, on: day) }
    }
  }
#endif
