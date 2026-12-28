#if os(macOS)
  import SwiftUI

  /// Adds, edits and deletes the user's own agents, and shows the command line they would run.
  struct CustomAgentsSettingsView: View {
    let model: AgentsModel
    @State private var newDraft: CustomAgentDraft?

    var body: some View {
      Text("Custom Agents").font(.headline)
      Text(
        "Any command-line tool, without code. It is started directly, never through a shell, "
          + "and asks for your approval the first time it runs and after every edit. "
          + "Placeholders: {ticket.key} {ticket.title} {ticket.description} {prompt} {worktree}."
      )
      .font(.caption)
      .foregroundStyle(.secondary)
      ForEach(model.configuration.customAgents) { agent in
        DisclosureGroup {
          CustomAgentEditor(model: model, draft: CustomAgentDraft(agent), isNew: false) {}
        } label: {
          Text(agent.name)
          if !model.configuration.isConfirmed(agent) {
            Text("asks before its next run").font(.caption).foregroundStyle(.secondary)
          }
        }
      }
      if let draft = newDraft {
        CustomAgentEditor(model: model, draft: draft, isNew: true) { newDraft = nil }
          .id(draft.id)
      } else {
        Button("Add Custom Agent") { newDraft = CustomAgentDraft(name: "New Agent") }
      }
    }
  }

  private struct CustomAgentEditor: View {
    let model: AgentsModel
    @State var draft: CustomAgentDraft
    let isNew: Bool
    /// Called after a new agent is saved or discarded.
    let finish: () -> Void

    var body: some View {
      let issues = draft.issues(reservedIDs: model.configuration.reservedIDs(excluding: draft.id))
      TextField("Name", text: $draft.name)
      TextField("Executable", text: $draft.executable, prompt: Text("/usr/local/bin/my-agent"))
        .font(.body.monospaced())
      TextField(
        "Arguments", text: $draft.argumentsText,
        prompt: Text("One argument per line, such as --prompt={prompt}"), axis: .vertical
      )
      .font(.body.monospaced())
      TextField(
        "Environment", text: $draft.environmentText,
        prompt: Text("Names to pass through, one per line. Never values."), axis: .vertical
      )
      .font(.body.monospaced())
      Text(
        "One line is one argument. Ticket text in an argument cannot become an option: write "
          + "--option={prompt}, or put a lone -- before it. Use {{ and }} for literal braces. "
          + "Only the variables you list, and PATH, HOME and a few basics, reach the program. "
          + "Arguments are stored as plain settings: never put a key or token in one. "
          + "Mind how the program reads its options: in -v={prompt} the text is still a value "
          + "only if -v takes one, and an @ prefix may make a tool read a file."
      )
      .font(.caption)
      .foregroundStyle(.secondary)
      ForEach(Array(issues.enumerated()), id: \.offset) { _, issue in
        Label {
          Text(verbatim: issue.description)
        } icon: {
          Image(systemName: "exclamationmark.triangle")
        }
        .font(.caption)
        .foregroundStyle(.red)
      }
      GroupBox("Command with sample values. Nothing is run.") {
        Text(verbatim: previewText)
          .font(.caption.monospaced())
          .textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      HStack {
        Button(isNew ? "Add" : "Save", action: save).disabled(!issues.isEmpty)
        Button(isNew ? "Discard" : "Delete", role: .destructive, action: remove)
      }
    }

    private var previewText: String {
      switch draft.preview() {
      case .success(let command): command.displayText
      case .failure(let error): error.userMessage
      }
    }

    private func save() {
      guard model.configuration.saveCustomAgent(draft.definition).isEmpty else { return }
      finish()
    }

    private func remove() {
      model.configuration.removeCustomAgent(id: draft.id)
      finish()
    }
  }
#endif
