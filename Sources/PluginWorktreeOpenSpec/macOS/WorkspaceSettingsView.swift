#if os(macOS)
  import DevHubCore
  import SwiftUI

  struct WorkspaceSettingsView: View {
    @Bindable var model: WorkspaceModel
    @State private var expandedMappings: Set<UUID>
    @State private var draftMapping: RepoMapping?

    init(model: WorkspaceModel) {
      self.model = model
      switch model.projectFocusRequest?.target {
      case .existing(let id):
        _expandedMappings = State(initialValue: [id])
        _draftMapping = State(initialValue: nil)
      case .draft(let prefix):
        _expandedMappings = State(initialValue: [])
        _draftMapping = State(
          initialValue: RepoMapping(projectPrefix: prefix, localRepoPath: "", worktreesRoot: ""))
      case nil:
        _expandedMappings = State(initialValue: [])
        _draftMapping = State(initialValue: nil)
      }
    }

    var body: some View {
      ForEach($model.configuration.mappings) { $mapping in
        DisclosureGroup(
          isExpanded: expansionBinding(for: mapping.id),
          content: {
            RepoMappingEditor(mapping: $mapping)
            Button(L10n.string("Remove Project"), role: .destructive) {
              expandedMappings.remove(mapping.id)
              model.configuration.mappings.removeAll { $0.id == mapping.id }
            }
          },
          label: {
            Text(
              mapping.projectPrefix.isEmpty ? L10n.string("New project") : mapping.projectPrefix)
          }
        )
      }
      if let draft = draftMapping {
        DisclosureGroup(
          isExpanded: .constant(true),
          content: {
            RepoMappingEditor(
              mapping: Binding(
                get: { draftMapping ?? draft },
                set: { draftMapping = $0 }
              )
            )
            HStack {
              Button(L10n.string("Add")) {
                guard let current = draftMapping, (try? current.validated()) != nil else { return }
                model.addMapping(current)
                draftMapping = nil
              }
              .disabled((try? draft.validated()) == nil)
              Button(L10n.string("Discard"), role: .destructive) {
                draftMapping = nil
              }
            }
          },
          label: {
            Text(
              draft.projectPrefix.isEmpty ? L10n.string("New project") : draft.projectPrefix)
          }
        )
      } else {
        Button(L10n.string("Connect Project…")) {
          draftMapping = RepoMapping(projectPrefix: "", localRepoPath: "", worktreesRoot: "")
        }
      }
      Toggle(isOn: $model.configuration.pushesAfterApply) {
        Text(L10n.string("Push the branch after a successful apply"))
        Text(L10n.string("Off by default. Notch Hub never pushes otherwise."))
      }
      MultilinePathListField(
        title: L10n.string("Extra tool folders"),
        text: $model.configuration.toolDirectories.lines,
        prompt: L10n.string("One per line, for git, openspec and node"),
        isAddDisabled: false
      ) {
        let initialPath =
          model.configuration.toolDirectories.last(where: {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
          }) ?? ""
        guard
          let folder = WorkspaceFolderChooser.chooseDirectory(
            message: L10n.string("Choose a folder containing git, openspec, or node."),
            initialPath: initialPath,
            canCreateDirectories: false
          ),
          !model.configuration.toolDirectories.contains(folder)
        else { return }
        model.configuration.toolDirectories.append(folder)
      }
      .task(id: model.projectFocusRequest) {
        guard let request = model.projectFocusRequest else { return }
        switch request.target {
        case .existing(let id):
          expandedMappings.insert(id)
        case .draft(let prefix):
          if draftMapping?.projectPrefix.caseInsensitiveCompare(prefix) != .orderedSame {
            draftMapping = RepoMapping(projectPrefix: prefix, localRepoPath: "", worktreesRoot: "")
          }
        }
        model.consumeProjectFocusRequest(request.id)
      }
    }

    private func expansionBinding(for id: UUID) -> Binding<Bool> {
      Binding(
        get: { expandedMappings.contains(id) },
        set: { isExpanded in
          if isExpanded {
            expandedMappings.insert(id)
          } else {
            expandedMappings.remove(id)
          }
        }
      )
    }
  }

  private struct MultilinePathListField: View {
    let title: String
    @Binding var text: String
    let prompt: String
    let isAddDisabled: Bool
    let onAdd: () -> Void

    var body: some View {
      LabeledContent(title) {
        HStack(alignment: .top, spacing: 6) {
          TextField(title, text: $text, prompt: Text(prompt), axis: .vertical)
            .labelsHidden()
          Button(L10n.string("Add…"), action: onAdd)
            .disabled(isAddDisabled)
        }
      }
    }
  }

  private struct RepoMappingEditor: View {
    @Binding var mapping: RepoMapping
    @State private var skippedFilesCount = 0

    var body: some View {
      let isWorktreesRootBlank =
        mapping.worktreesRoot.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      TextField(L10n.string("Jira project"), text: $mapping.projectPrefix, prompt: Text("APP"))
      LabeledContent(L10n.string("Repository")) {
        HStack(spacing: 6) {
          TextField(
            L10n.string("Repository"), text: $mapping.localRepoPath, prompt: Text("~/Developer/app")
          )
          .labelsHidden()
          Button(L10n.string("Choose…")) {
            if let path = WorkspaceFolderChooser.chooseDirectory(
              message: L10n.string("Choose the local Git repository folder."),
              initialPath: mapping.localRepoPath,
              canCreateDirectories: false
            ) {
              mapping.localRepoPath = path
            }
          }
        }
      }
      TextField(L10n.string("Base branch"), text: $mapping.baseBranch, prompt: Text("main"))
      LabeledContent(L10n.string("Worktrees folder")) {
        HStack(spacing: 6) {
          TextField(
            L10n.string("Worktrees folder"), text: $mapping.worktreesRoot,
            prompt: Text(worktreesPrompt)
          )
          .labelsHidden()
          if !isWorktreesRootBlank {
            Button(L10n.string("Auto")) {
              mapping.worktreesRoot = ""
            }
          }
          Button(L10n.string("Choose…")) {
            let initialPath =
              isWorktreesRootBlank
              ? (mapping.defaultWorktreesRootPath ?? mapping.localRepoPath)
              : mapping.worktreesRoot
            if let path = WorkspaceFolderChooser.chooseDirectory(
              message: L10n.string("Choose the folder where worktrees will be created."),
              initialPath: initialPath,
              canCreateDirectories: true
            ) {
              mapping.worktreesRoot = path
            }
          }
        }
      }
      MultilinePathListField(
        title: L10n.string("Files to copy"),
        text: $mapping.copiedFiles.lines,
        prompt: L10n.string("One per line, such as .env"),
        isAddDisabled: mapping.repositoryURL == nil
      ) {
        let result = WorkspaceFolderChooser.chooseFiles(
          message: L10n.string(
            "Choose files inside the repository to copy into new worktrees."),
          for: mapping
        )
        skippedFilesCount = result.skippedCount
        for file in result.added where !mapping.copiedFiles.contains(file) {
          mapping.copiedFiles.append(file)
        }
      }
      .onChange(of: mapping.localRepoPath) {
        skippedFilesCount = 0
      }
      if skippedFilesCount > 0 {
        Text(
          L10n.format(
            "%lld selected files were skipped because they are outside the repository or inside .git.",
            skippedFilesCount
          )
        )
        .font(.caption)
        .foregroundStyle(.secondary)
      }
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

    private var worktreesPrompt: String {
      if let defaultPath = mapping.defaultWorktreesRootPath {
        return L10n.format("Auto: %@", RepoMapping.displayPath(defaultPath))
      }
      return L10n.string("Automatic (next to repository)")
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
