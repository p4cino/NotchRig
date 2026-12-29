#if os(macOS)
  import SwiftUI

  /// Settings › Plugins › Bookmarks: the browser, the permission and the folders.
  struct BookmarksSettingsView: View {
    @Bindable var model: BookmarksModel
    @Bindable private var settings: BookmarksSettings

    @State private var newFolder = ""
    @State private var error: String?

    init(model: BookmarksModel) {
      self.model = model
      settings = model.settings
    }

    var body: some View {
      Picker(L10n.string("Save the tab of"), selection: $settings.values.browser) {
        ForEach(BrowserPreference.allCases) { preference in
          Text(preference.displayName).tag(preference)
        }
      }
      .onChange(of: settings.values.browser) { model.refreshConnection() }
      LabeledContent(L10n.string("Automation"), value: accessSummary)
      if let actionTitle = accessActionTitle {
        Button(actionTitle, action: { model.connect() })
      }
      Section(L10n.string("Folders")) {
        ForEach(model.library.folders) { folder in
          FolderRow(model: model, folder: folder, error: $error)
        }
        HStack {
          TextField(L10n.string("New folder"), text: $newFolder)
            .onSubmit(addFolder)
          Button(L10n.string("Add"), action: addFolder)
            .disabled(newFolder.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        if let error {
          Text(error).foregroundStyle(.orange)
        }
        Text(L10n.string("Deleting a folder keeps its bookmarks.")).foregroundStyle(.secondary)
      }
      .onAppear(perform: model.refreshConnection)
    }

    private var accessSummary: String {
      switch model.connection {
      case .ready(let browser): L10n.format("Allowed for %@", browser.displayName)
      case .needsConnection(let browser): L10n.format("Not asked yet for %@", browser.displayName)
      case .denied(let browser): L10n.format("Off for %@", browser.displayName)
      case .notRunning(let browser): L10n.format("%@ is not running", browser.displayName)
      case .noBrowser: L10n.string("No supported browser is running")
      case .ambiguous: L10n.string("Several browsers are running")
      case .unknown: L10n.string("Checking…")
      }
    }

    private var accessActionTitle: String? {
      switch model.connection {
      case .needsConnection(let browser): L10n.format("Connect %@", browser.displayName)
      case .denied: L10n.string("Open System Settings")
      default: nil
      }
    }

    private func addFolder() {
      do {
        try model.addFolder(named: newFolder)
        newFolder = ""
        error = nil
      } catch {
        self.error = FolderRow.message(for: error)
      }
    }
  }

  private struct FolderRow: View {
    let model: BookmarksModel
    let folder: BookmarkFolder
    @Binding var error: String?

    @State private var name: String

    init(model: BookmarksModel, folder: BookmarkFolder, error: Binding<String?>) {
      self.model = model
      self.folder = folder
      _error = error
      _name = State(initialValue: folder.name)
    }

    var body: some View {
      HStack {
        TextField(L10n.string("Folder name"), text: $name)
          .labelsHidden()
          .onSubmit(rename)
        Button(L10n.string("Delete Folder"), systemImage: "trash", role: .destructive) {
          try? model.deleteFolder(folder.id)
        }
        .labelStyle(.iconOnly)
      }
    }

    private func rename() {
      do {
        try model.renameFolder(folder.id, to: name)
        error = nil
      } catch {
        name = folder.name
        self.error = Self.message(for: error)
      }
    }

    static func message(for error: any Error) -> String {
      switch error as? BookmarkLibrary.Failure {
      case .invalidFolderName: L10n.string("Give the folder a name.")
      case .folderNameTaken: L10n.string("A folder with this name exists.")
      case .tooManyFolders: L10n.string("There are too many folders.")
      default: L10n.string("Could not change the folder.")
      }
    }
  }
#endif
