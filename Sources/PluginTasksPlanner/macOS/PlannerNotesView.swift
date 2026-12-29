#if os(macOS)
  import SwiftUI

  /// Quick notes, most recently edited first.
  struct PlannerNotesView: View {
    let model: TasksPlannerModel

    var body: some View {
      let notes = model.sortedNotes
      ScrollView {
        VStack(alignment: .leading, spacing: 6) {
          if notes.isEmpty {
            Text(L10n.string("No notes yet. Add one with +, or from the Command Palette."))
              .font(.caption)
              .foregroundStyle(.secondary)
          }
          ForEach(notes) { PlannerNoteRow(model: model, note: $0) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .scrollIndicators(.never)
    }
  }

  private struct PlannerNoteRow: View {
    let model: TasksPlannerModel
    let note: PlannerNote

    @State private var isEditing = false

    var body: some View {
      Button {
        isEditing = true
      } label: {
        Text(note.text)
          .font(.callout)
          .lineLimit(3)
          .multilineTextAlignment(.leading)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(8)
          .background(.white.opacity(0.06), in: .rect(cornerRadius: 8))
          .contentShape(.rect)
      }
      .buttonStyle(.plain)
      .contextMenu {
        Button(L10n.string("Edit…")) { isEditing = true }
        Button(L10n.string("Delete"), role: .destructive) {
          model.attempt { try model.deleteNote(note.id) }
        }
      }
      .popover(isPresented: $isEditing, arrowEdge: .bottom) {
        TextEditForm(
          initialText: note.text,
          isMultiline: true,
          onSave: { text in model.reason { try model.updateNote(note.id, text: text) } },
          onDone: { isEditing = false }
        )
        .padding(12)
        .frame(width: 320)
      }
    }
  }
#endif
