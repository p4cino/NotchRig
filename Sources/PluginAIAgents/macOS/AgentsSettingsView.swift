#if os(macOS)
  import DevHubCore
  import SwiftUI

  struct AgentsSettingsView: View {
    @Bindable var model: AgentsModel

    var body: some View {
      ForEach($model.configuration.templates) { $template in
        DisclosureGroup(template.name) {
          RunnerTemplateEditor(template: $template)
          Button("Remove Runner", role: .destructive) {
            model.configuration.templates.removeAll { $0.id == template.id }
          }
        }
      }
      HStack {
        Button("Add Runner", action: addRunner)
        Button("Add Missing Built-ins") {
          model.configuration.addMissingBuiltInTemplates()
        }
        .disabled(model.configuration.missingBuiltInTemplates.isEmpty)
        Button("Restore Built-in Runners", action: restoreBuiltIn)
      }
      TextField(
        "Extra tool folders", text: $model.configuration.toolDirectories.lines,
        prompt: Text("One per line, such as ~/.nvm/versions/node/v24.0.0/bin"), axis: .vertical)
      CustomAgentsSettingsView(model: model)
    }

    private func addRunner() {
      model.configuration.templates.append(
        RunnerTemplate(
          id: UUID().uuidString, name: "New Runner", executable: "",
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
      TextField("Name", text: $template.name)
      TextField("Executable", text: $template.executable, prompt: Text("Name or absolute path"))
      TextField("Arguments", text: $template.arguments.lines, axis: .vertical)
        .font(.body.monospaced())
      Text(
        "One argument per line, never evaluated by a shell. {prompt} and {directory} are filled in."
      )
      .font(.caption)
      .foregroundStyle(.secondary)
      Picker("Output format", selection: $template.format) {
        ForEach(RunnerTemplate.Format.allCases, id: \.self) { Text($0.title).tag($0) }
      }
      Picker("Prompt", selection: $template.promptDelivery) {
        ForEach(RunnerTemplate.PromptDelivery.allCases, id: \.self) { Text($0.title).tag($0) }
      }
    }
  }
#endif
