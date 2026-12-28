#if os(macOS)
  import SwiftUI

  /// Tasks that are overdue or not yet scheduled. Dropping a task here puts it back in the inbox.
  struct PlannerInboxView: View {
    let model: TasksPlannerModel

    @State private var isTargeted = false
    @State private var showsDone = false
    @State private var showsReminders = true
    @State private var isAddingReminder = false

    var body: some View {
      let board = model.board
      ScrollView(.vertical) {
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
          remindersSection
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

    private var remindersSection: some View {
      let reminders = model.sortedReminders
      return VStack(alignment: .leading, spacing: 4) {
        HStack(spacing: 4) {
          Button {
            showsReminders.toggle()
          } label: {
            HStack(spacing: 3) {
              Image(systemName: showsReminders ? "chevron.down" : "chevron.right")
                .font(.system(size: 8, weight: .semibold))
              Text(
                model.isRemindersConnected && model.reminderAccess == .granted
                  && !reminders.isEmpty
                  ? "Reminders (\(reminders.count))" : "Reminders"
              )
              .font(.caption.weight(.semibold))
            }
            .foregroundStyle(.secondary)
          }
          .buttonStyle(.plain)
          Spacer(minLength: 4)
          if model.isRemindersConnected && model.reminderAccess == .granted {
            Button("Add Reminder", systemImage: "plus") { isAddingReminder = true }
              .labelStyle(.iconOnly)
              .buttonStyle(.plain)
              .font(.caption)
              .foregroundStyle(.secondary)
              .help("Add Reminder")
              .popover(isPresented: $isAddingReminder, arrowEdge: .bottom) {
                ReminderQuickAddForm(model: model) { isAddingReminder = false }
                  .padding(12)
                  .frame(width: 280)
              }
          }
        }
        .padding(.top, 4)

        if showsReminders {
          remindersBody(reminders)
        }
      }
    }

    @ViewBuilder private func remindersBody(_ reminders: [PlannerReminder]) -> some View {
      if !model.isRemindersConnected || model.reminderAccess == .undetermined {
        Button(
          "Connect Reminders", systemImage: "list.bullet.circle", action: model.connectReminders
        )
        .buttonStyle(.notch)
        .controlSize(.mini)
        .help("Show and manage your Apple Reminders alongside your local tasks.")
      } else if model.reminderAccess == .denied {
        Button(
          "Reminders Access…", systemImage: "exclamationmark.circle",
          action: model.connectReminders
        )
        .buttonStyle(.notch)
        .controlSize(.mini)
        .help("Reminders access is off. Open System Settings to allow it.")
      } else if reminders.isEmpty {
        Text("No open reminders.")
          .font(.caption)
          .foregroundStyle(.secondary)
      } else {
        ForEach(reminders) { PlannerReminderRow(model: model, reminder: $0) }
      }
    }
  }

  private struct PlannerReminderRow: View {
    let model: TasksPlannerModel
    let reminder: PlannerReminder

    var body: some View {
      let overdue = reminder.isOverdue(relativeTo: model.today, in: model.calendar)
      let due = reminder.dueText(relativeTo: model.today, in: model.calendar)
      HStack(alignment: .top, spacing: 6) {
        Button(
          reminder.isCompleted ? "Reopen Reminder" : "Complete Reminder",
          systemImage: reminder.isCompleted ? "checkmark.circle.fill" : "circle"
        ) {
          model.toggleReminder(reminder.id, isCompleted: !reminder.isCompleted)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.plain)
        .foregroundStyle(reminder.isCompleted ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
        VStack(alignment: .leading, spacing: 1) {
          Text(reminder.title)
            .font(.callout)
            .strikethrough(reminder.isCompleted)
            .foregroundStyle(reminder.isCompleted ? .secondary : .primary)
            .lineLimit(2)
          if due != nil || reminder.listName != nil || reminder.priorityBucket == .high {
            HStack(spacing: 4) {
              if reminder.priorityBucket == .high {
                Text("!")
                  .fontWeight(.bold)
                  .foregroundStyle(.orange)
              }
              if let due {
                Text(due)
                  .foregroundStyle(overdue ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
              }
              if let listName = reminder.listName {
                Text(listName)
                  .foregroundStyle(.secondary)
                  .lineLimit(1)
              }
            }
            .font(.caption2)
          }
        }
        Spacer(minLength: 0)
      }
      .contentShape(.rect)
    }
  }

  private struct ReminderQuickAddForm: View {
    enum DueChoice: Hashable {
      case none
      case today
      case tomorrow
      case custom
    }

    let model: TasksPlannerModel
    let onCreated: () -> Void

    @State private var title = ""
    @State private var dueChoice = DueChoice.none
    @State private var customDate = Date()
    @State private var message: String?
    @State private var isSaving = false
    @FocusState private var isFocused: Bool

    var body: some View {
      VStack(alignment: .leading, spacing: 8) {
        TextField("New reminder", text: $title)
          .textFieldStyle(.plain)
          .font(.callout)
          .focused($isFocused)
          .onSubmit(save)
        Picker("Due", selection: $dueChoice) {
          Text("None").tag(DueChoice.none)
          Text("Today").tag(DueChoice.today)
          Text("Tomorrow").tag(DueChoice.tomorrow)
          Text("Date").tag(DueChoice.custom)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        if dueChoice == .custom {
          DatePicker(
            "Due date", selection: $customDate, displayedComponents: [.date]
          )
          .datePickerStyle(.compact)
          .labelsHidden()
        }
        HStack {
          Text(message ?? " ")
            .font(.caption)
            .foregroundStyle(.red)
            .lineLimit(1)
          Spacer(minLength: 8)
          Button("Add", action: save)
            .keyboardShortcut(.defaultAction)
            .disabled(isSaving)
        }
      }
      .onAppear { isFocused = true }
      .onChange(of: title) { message = nil }
    }

    private func save() {
      guard !isSaving else { return }
      isSaving = true
      message = nil
      let title = self.title
      let choice = dueChoice
      let custom = customDate
      Task { @MainActor in
        let created: PlannerReminder?
        switch choice {
        case .none:
          created = await model.addReminder(title: title, dueDate: nil)
        case .today:
          created = await model.addReminder(title: title, dueDay: model.today)
        case .tomorrow:
          created = await model.addReminder(
            title: title, dueDay: model.today.adding(days: 1, in: model.calendar))
        case .custom:
          created = await model.addReminder(
            title: title, dueDay: PlannerDay(custom, in: model.calendar))
        }
        isSaving = false
        if created != nil {
          self.title = ""
          message = nil
          onCreated()
        } else {
          message = model.reminderError ?? PlannerReminderError.saveFailed.message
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
