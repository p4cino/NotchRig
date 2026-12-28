#if os(macOS)
  import SwiftUI

  /// Settings › Plugins › Launcher: snippet manager, optional global shortcut, and scope info.
  struct LauncherSettingsView: View {
    @Bindable var model: LauncherModel
    @Bindable private var settings: LauncherSettings

    @State private var newTitle = ""
    @State private var newKeyword = ""
    @State private var newBody = ""

    init(model: LauncherModel) {
      self.model = model
      self.settings = model.settings
    }

    var body: some View {
      Section("Shortcut & Privacy") {
        Toggle(
          "Enable global shortcut (\(LauncherShortcut.defaultShortcut.displayString))",
          isOn: Binding(
            get: { model.isGlobalShortcutEnabled },
            set: { model.setGlobalShortcutEnabled($0) }
          )
        )
        .disabled(!model.isGlobalShortcutAvailable)
        Text(shortcutStatusText)
          .font(.footnote)
          .foregroundStyle(isShortcutConflict ? .orange : .secondary)

        Toggle(
          "Hide launcher panel from screen capture",
          isOn: $settings.values.hidePanelFromScreenCapture
        )
      }

      Section("Snippets") {
        if model.refusedSymbolicLink {
          Text("Snippet storage was refused because the directory or file is a symbolic link.")
            .font(.footnote)
            .foregroundStyle(.orange)
        } else if model.recoveredFromDamage {
          Text("The previous snippet file was damaged and kept as snippets.damaged.json.")
            .font(.footnote)
            .foregroundStyle(.orange)
        }

        ForEach(model.snippetLibrary.snippets) { snippet in
          LauncherSnippetRow(model: model, snippet: snippet)
        }

        VStack(alignment: .leading, spacing: 6) {
          TextField("Snippet title", text: $newTitle)
          TextField("Optional keyword (e.g. ;sig)", text: $newKeyword)
          TextField("Snippet text", text: $newBody, axis: .vertical)
            .lineLimit(2...5)
          HStack {
            if let error = model.snippetError {
              Text(error)
                .font(.footnote)
                .foregroundStyle(.orange)
            }
            Spacer()
            Button("Add Snippet") {
              let draft = LauncherSnippetDraft(
                title: newTitle,
                keyword: newKeyword,
                body: newBody
              )
              if model.addSnippet(draft) {
                newTitle = ""
                newKeyword = ""
                newBody = ""
              }
            }
          }
        }
      }

      Section("File Search Scope") {
        Text(LauncherFileSearchScope.summary)
          .font(.footnote)
          .foregroundStyle(.secondary)
      }
    }

    private var isShortcutConflict: Bool {
      if case .conflict = model.hotkeyStatus { return true }
      return false
    }

    private var shortcutStatusText: String {
      switch model.hotkeyStatus {
      case .registered(let shortcut):
        "Press \(shortcut.displayString) from any app to open the launcher. "
          + "No Accessibility permission required."
      case .conflict(let shortcut, let osStatus):
        "Could not register \(shortcut.displayString) (error \(osStatus)). "
          + "Another app or macOS shortcut may already use it."
      case .disabled:
        "Off by default. Turn on to register \(LauncherShortcut.defaultShortcut.displayString) "
          + "via Carbon without Accessibility permission."
      case .unavailable:
        "Global shortcuts are unavailable in this environment."
      }
    }
  }

  private struct LauncherSnippetRow: View {
    let model: LauncherModel
    let snippet: LauncherSnippet

    @State private var isEditing = false
    @State private var title: String
    @State private var keyword: String
    @State private var bodyText: String

    init(model: LauncherModel, snippet: LauncherSnippet) {
      self.model = model
      self.snippet = snippet
      _title = State(initialValue: snippet.title)
      _keyword = State(initialValue: snippet.keyword)
      _bodyText = State(initialValue: snippet.body)
    }

    var body: some View {
      VStack(alignment: .leading, spacing: 4) {
        HStack {
          VStack(alignment: .leading, spacing: 1) {
            Text(snippet.title)
              .font(.callout.weight(.medium))
            Text(snippet.previewText)
              .font(.caption)
              .foregroundStyle(.secondary)
              .lineLimit(1)
          }
          Spacer()
          Button("Copy", systemImage: "doc.on.doc") {
            _ = model.copySnippet(snippet.id)
          }
          .labelStyle(.iconOnly)
          .controlSize(.small)
          Button("Edit", systemImage: "pencil") {
            title = snippet.title
            keyword = snippet.keyword
            bodyText = snippet.body
            isEditing = true
          }
          .labelStyle(.iconOnly)
          .controlSize(.small)
          .popover(isPresented: $isEditing, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 8) {
              TextField("Title", text: $title)
              TextField("Optional keyword", text: $keyword)
              TextField("Text", text: $bodyText, axis: .vertical)
                .lineLimit(3...6)
              HStack {
                Button("Delete", role: .destructive) {
                  if model.deleteSnippet(snippet.id) {
                    isEditing = false
                  }
                }
                Spacer()
                Button("Save") {
                  let draft = LauncherSnippetDraft(title: title, keyword: keyword, body: bodyText)
                  if model.updateSnippet(snippet.id, with: draft) {
                    isEditing = false
                  }
                }
                .keyboardShortcut(.defaultAction)
              }
            }
            .textFieldStyle(.roundedBorder)
            .padding(12)
            .frame(width: 320)
          }
          Button("Delete", systemImage: "trash", role: .destructive) {
            _ = model.deleteSnippet(snippet.id)
          }
          .labelStyle(.iconOnly)
          .controlSize(.small)
        }
      }
    }
  }
#endif
