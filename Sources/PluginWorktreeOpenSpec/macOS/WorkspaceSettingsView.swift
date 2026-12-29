#if os(macOS)
  import DevHubCore
  import SwiftUI

  struct WorkspaceSettingsView: View {
    @Bindable var model: WorkspaceModel

    var body: some View {
      ForEach($model.configuration.mappings) { $mapping in
        DisclosureGroup(
          mapping.projectPrefix.isEmpty ? L10n.string("New project") : mapping.projectPrefix
        ) {
          RepoMappingEditor(mapping: $mapping)
          Button(L10n.string("Remove Project"), role: .destructive) {
            model.configuration.mappings.removeAll { $0.id == mapping.id }
          }
        }
      }
      Button(L10n.string("Connect Project…")) {
        model.configuration.mappings.append(
          RepoMapping(projectPrefix: "", localRepoPath: "", worktreesRoot: ""))
      }
      Toggle(isOn: $model.configuration.pushesAfterApply) {
        Text(L10n.string("Push the branch after a successful apply"))
        Text(L10n.string("Off by default. Notch Hub never pushes otherwise."))
      }
      TextField(
        L10n.string("Extra tool folders"), text: $model.configuration.toolDirectories.lines,
        prompt: Text(L10n.string("One per line, for git, openspec and node")), axis: .vertical)
    }
  }

  private struct RepoMappingEditor: View {
    @Binding var mapping: RepoMapping

    var body: some View {
      TextField(L10n.string("Jira project"), text: $mapping.projectPrefix, prompt: Text("APP"))
      TextField(
        L10n.string("Repository"), text: $mapping.localRepoPath, prompt: Text("~/Developer/app"))
      TextField(L10n.string("Base branch"), text: $mapping.baseBranch, prompt: Text("main"))
      TextField(
        L10n.string("Worktrees folder"), text: $mapping.worktreesRoot,
        prompt: Text("~/Developer/app-worktrees"))
      TextField(
        L10n.string("Files to copy"), text: $mapping.copiedFiles.lines,
        prompt: Text(L10n.string("One per line, such as .env")), axis: .vertical)
      Picker(L10n.string("Then run"), selection: $mapping.postWorktreeHook) {
        Text(L10n.string("Nothing")).tag(PostWorktreeHook?.none)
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
