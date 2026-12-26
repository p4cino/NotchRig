#if os(macOS)
  import DevHubCore
  import SwiftUI

  struct WorkspaceSettingsView: View {
    @Bindable var model: WorkspaceModel

    var body: some View {
      ForEach($model.configuration.mappings) { $mapping in
        DisclosureGroup(mapping.projectPrefix.isEmpty ? "New project" : mapping.projectPrefix) {
          RepoMappingEditor(mapping: $mapping)
          Button("Remove Project", role: .destructive) {
            model.configuration.mappings.removeAll { $0.id == mapping.id }
          }
        }
      }
      Button("Connect Project…") {
        model.configuration.mappings.append(
          RepoMapping(projectPrefix: "", localRepoPath: "", worktreesRoot: ""))
      }
      Toggle(isOn: $model.configuration.pushesAfterApply) {
        Text("Push the branch after a successful apply")
        Text("Off by default. Notch Hub never pushes otherwise.")
      }
      TextField(
        "Extra tool folders", text: $model.configuration.toolDirectories.lines,
        prompt: Text("One per line, for git, openspec and node"), axis: .vertical)
    }
  }

  private struct RepoMappingEditor: View {
    @Binding var mapping: RepoMapping

    var body: some View {
      TextField("Jira project", text: $mapping.projectPrefix, prompt: Text("APP"))
      TextField("Repository", text: $mapping.localRepoPath, prompt: Text("~/Developer/app"))
      TextField("Base branch", text: $mapping.baseBranch, prompt: Text("main"))
      TextField(
        "Worktrees folder", text: $mapping.worktreesRoot,
        prompt: Text("~/Developer/app-worktrees"))
      TextField(
        "Files to copy", text: $mapping.copiedFiles.lines,
        prompt: Text("One per line, such as .env"), axis: .vertical)
      Picker("Then run", selection: $mapping.postWorktreeHook) {
        Text("Nothing").tag(PostWorktreeHook?.none)
        ForEach(PostWorktreeHook.allCases, id: \.self) { hook in
          Text(hook.command.joined(separator: " ")).tag(Optional(hook))
        }
      }
      if let problem {
        Label(problem, systemImage: "exclamationmark.triangle")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
    }

    private var problem: String? {
      do {
        _ = try mapping.validated()
        return nil
      } catch {
        return error.description
      }
    }
  }
#endif
