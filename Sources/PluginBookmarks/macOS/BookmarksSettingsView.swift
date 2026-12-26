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
      Picker("Save the tab of", selection: $settings.values.browser) {
        ForEach(BrowserPreference.allCases) { preference in
          Text(preference.displayName).tag(preference)
        }
      }
      .onChange(of: settings.values.browser) { model.refreshConnection() }
      LabeledContent("Automation", value: accessSummary)
      if let action = accessAction {
        Button(action.title, action: model.connect)
      }
      Section("Folders") {
        ForEach(model.library.folders) { folder in
          FolderRow(model: model, folder: folder, error: $error)
        }
        HStack {
          TextField("New folder", text: $newFolder)
            .onSubmit(addFolder)
          Button("Add", action: addFolder)
            .disabled(newFolder.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        if let error {
          Text(error).foregroundStyle(.orange)
        }
        Text("Deleting a folder keeps its bookmarks.").foregroundStyle(.secondary)
      }
      .onAppear(perform: model.refreshConnection)
    }

    private var accessSummary: String {
      switch model.connection {
      case .ready(let browser): "Allowed for \(browser.displayName)"
      case .needsConnection(let browser): "Not asked yet for \(browser.displayName)"
      case .denied(let browser): "Off for \(browser.displayName)"
      case .notRunning(let browser): "\(browser.displayName) is not running"
      case .noBrowser: "No supported browser is running"
      case .ambiguous: "Several browsers are running"
      case .unknown: "Checking…"
      }
    }

    private var accessAction: (title: String, Void)? {
      switch model.connection {
      case .needsConnection(let browser): ("Connect \(browser.displayName)", ())
      case .denied: ("Open System Settings", ())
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
        TextField("Folder name", text: $name)
          .labelsHidden()
          .onSubmit(rename)
        Button("Delete Folder", systemImage: "trash", role: .destructive) {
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
      case .invalidFolderName: "Give the folder a name."
      case .folderNameTaken: "A folder with this name exists."
      case .tooManyFolders: "There are too many folders."
      default: "Could not change the folder."
      }
    }
  }
#endif
