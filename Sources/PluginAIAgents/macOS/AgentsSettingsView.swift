#if os(macOS)
  import DevHubCore
  import SwiftUI

  struct AgentsSettingsView: View {
    @Bindable var model: AgentsModel

    var body: some View {
      ForEach($model.configuration.templates) { $template in
        DisclosureGroup {
          RunnerTemplateEditor(template: $template)
          Button(L10n.string("Remove Runner"), role: .destructive) {
            model.configuration.templates.removeAll { $0.id == template.id }
          }
        } label: {
          Text(template.name)
          if !model.isAvailable(template) {
            Text(L10n.string("not installed"))
              .font(.caption)
              .foregroundStyle(.secondary)
          }
        }
      }
      HStack {
        Button(L10n.string("Add Runner"), action: addRunner)
        Button(L10n.string("Add Missing Built-ins")) {
          model.configuration.addMissingBuiltInTemplates()
        }
        .disabled(model.configuration.missingBuiltInTemplates.isEmpty)
        Button(L10n.string("Restore Built-in Runners"), action: restoreBuiltIn)
      }
      .onAppear(perform: model.refreshRunners)
      TextField(
        L10n.string("Extra tool folders"), text: $model.configuration.toolDirectories.lines,
        prompt: Text(L10n.string("One per line, such as ~/.nvm/versions/node/v24.0.0/bin")),
        axis: .vertical)
      CustomAgentsSettingsView(model: model)
    }

    private func addRunner() {
      model.configuration.templates.append(
        RunnerTemplate(
          id: UUID().uuidString, name: L10n.string("New Runner"), executable: "",
          arguments: [RunnerTemplate.promptPlaceholder], format: .claudeCode,
          promptDelivery: .argument))
    }

    /// Resets the built-in runners and keeps the user's own.
    private func restoreBuiltIn() {
      let builtIn = RunnerTemplate.builtIn
      let own = model.configuration.templates.filter { template in
        !builtIn.contains { $0.id == template.id }
      }
      model.configuration.templates = builtIn + own
    }
  }

  private struct RunnerTemplateEditor: View {
    @Binding var template: RunnerTemplate

    var body: some View {
      TextField(L10n.string("Name"), text: $template.name)
      TextField(
        L10n.string("Executable"), text: $template.executable,
        prompt: Text(L10n.string("Name or absolute path")))
      TextField(L10n.string("Arguments"), text: $template.arguments.lines, axis: .vertical)
        .font(.body.monospaced())
      Text(
        L10n.string(
          "One argument per line, never evaluated by a shell. {prompt} and {directory} are filled in."
        )
      )
      .font(.caption)
      .foregroundStyle(.secondary)
      Picker(L10n.string("Output format"), selection: $template.format) {
        ForEach(RunnerTemplate.Format.allCases, id: \.self) { Text($0.title).tag($0) }
      }
      Picker(L10n.string("Prompt"), selection: $template.promptDelivery) {
        ForEach(RunnerTemplate.PromptDelivery.allCases, id: \.self) { Text($0.title).tag($0) }
      }
    }
  }
#endif
