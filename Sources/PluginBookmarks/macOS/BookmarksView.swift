#if os(macOS)
  import SwiftUI

  /// The plugin's tab in the expanded notch.
  struct BookmarksView: View {
    @Bindable var model: BookmarksModel

    @State private var isSearchPresented = false
    @FocusState private var isSearchFocused: Bool

    var body: some View {
      VStack(spacing: 8) {
        header
        StatusLine(model: model)
        FolderBar(model: model)
        list
      }
      .onAppear(perform: model.refreshConnection)
    }

    // MARK: Header

    private var header: some View {
      HStack(spacing: 8) {
        SaveButton(model: model)
        Spacer(minLength: 0)
        if !model.searchQuery.isEmpty {
          Button(L10n.string("Clear Search"), systemImage: "xmark.circle.fill") {
            model.searchQuery = ""
          }
          .labelStyle(.iconOnly)
          .buttonStyle(.borderless)
          .foregroundStyle(.secondary)
          .help(L10n.string("Clear Search"))
          Text(model.searchQuery)
            .lineLimit(1)
            .foregroundStyle(.secondary)
            .frame(maxWidth: 120, alignment: .trailing)
        }
        Button(L10n.string("Search"), systemImage: "magnifyingglass") {
          isSearchPresented = true
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.notch)
        .help(L10n.string("Search Bookmarks"))
        .popover(isPresented: $isSearchPresented, arrowEdge: .bottom) {
          searchPopover
        }
      }
      .controlSize(.small)
    }

    private var searchPopover: some View {
      HStack(spacing: 6) {
        Image(systemName: "magnifyingglass")
          .foregroundStyle(.secondary)
        TextField(L10n.string("Search title, address, tags, notes…"), text: $model.searchQuery)
          .textFieldStyle(.plain)
          .focused($isSearchFocused)
          .onSubmit { isSearchPresented = false }
      }
      .padding(10)
      .frame(width: 260)
      .onAppear { isSearchFocused = true }
    }

    // MARK: List

    @ViewBuilder private var list: some View {
      if model.results.isEmpty {
        Text(emptyText)
          .foregroundStyle(.secondary)
          .multilineTextAlignment(.center)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        ScrollView {
          LazyVStack(spacing: 2) {
            ForEach(model.results) { bookmark in
              BookmarkRow(model: model, bookmark: bookmark)
            }
          }
        }
      }
    }

    private var emptyText: String {
      if !model.searchQuery.isEmpty {
        return L10n.format("No bookmark matches “%@”.", model.searchQuery)
      }
      if model.library.bookmarks.isEmpty {
        return L10n.string("Open a page in your browser, then press Save Current Tab.")
      }
      return L10n.string("Nothing in this folder yet.")
    }
  }

  // MARK: Save and status

  private struct SaveButton: View {
    let model: BookmarksModel

    var body: some View {
      switch model.connection {
      case .needsConnection(let browser):
        Button(
          L10n.format("Connect %@", browser.displayName), systemImage: "lock.open",
          action: { model.connect() }
        )
        .buttonStyle(.notchProminent)
      case .denied:
        Button(
          L10n.string("Open System Settings"), systemImage: "gearshape", action: { model.connect() }
        )
        .buttonStyle(.notchProminent)
      default:
        Button(L10n.string("Save Current Tab"), systemImage: "bookmark") {
          model.saveCurrentTab()
        }
        .buttonStyle(.notchProminent)
        .disabled(model.captureState == .capturing)
      }
    }
  }

  private struct StatusLine: View {
    let model: BookmarksModel

    var body: some View {
      if let text {
        HStack(spacing: 6) {
          if model.captureState == .capturing {
            ProgressView().controlSize(.small)
          }
          Text(text)
            .lineLimit(2)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.caption)
        .foregroundStyle(isProblem ? .orange : .secondary)
      }
    }

    private var isProblem: Bool {
      if case .failed = model.captureState { return true }
      return model.storageError != nil || model.openFailure != nil
    }

    private var text: String? {
      if let failure = model.openFailure { return failure }
      if let error = model.storageError { return error }
      switch model.captureState {
      case .capturing:
        return L10n.string("Reading the tab…")
      case .saved(let title, let browser, let isNew):
        return isNew
          ? L10n.format("Saved “%1$@” from %2$@.", title, browser.displayName)
          : L10n.format("Updated “%1$@” from %2$@.", title, browser.displayName)
      case .failed(let failure):
        return failure.message
      case .idle:
        break
      }
      if model.recoveredFromDamage {
        return L10n.string("The bookmark file was damaged. It was kept as bookmarks.damaged.json.")
      }
      switch model.connection {
      case .ready(let browser):
        return L10n.format("Saves the front tab of %@.", browser.displayName)
      case .needsConnection(let browser): return BookmarkFailure.needsConnection(browser).message
      case .denied(let browser): return BookmarkFailure.automationDenied(browser).message
      case .notRunning(let browser): return BookmarkFailure.browserNotRunning(browser).message
      case .noBrowser: return BookmarkFailure.noBrowserRunning.message
      case .ambiguous(let browsers): return BookmarkFailure.ambiguous(browsers).message
      case .unknown: return nil
      }
    }
  }

  // MARK: Folders

  private struct FolderBar: View {
    @Bindable var model: BookmarksModel

    var body: some View {
      if !model.library.folders.isEmpty {
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 6) {
            chip(L10n.string("All"), filter: .all)
            chip(L10n.string("Unfiled"), filter: .unfiled)
            ForEach(model.library.folders) { folder in
              chip(folder.name, filter: .folder(folder.id))
            }
          }
        }
        .controlSize(.small)
      }
    }

    @ViewBuilder private func chip(_ title: String, filter: BookmarksModel.FolderFilter)
      -> some View
    {
      if model.folderFilter == filter {
        Button(title) { model.folderFilter = filter }
          .buttonStyle(.notchProminent)
      } else {
        Button(title) { model.folderFilter = filter }
          .buttonStyle(.notch)
      }
    }
  }

  // MARK: Rows

  private struct BookmarkRow: View {
    let model: BookmarksModel
    let bookmark: Bookmark

    @State private var isEditing = false

    var body: some View {
      HStack(spacing: 6) {
        Button {
          model.open(bookmark)
        } label: {
          VStack(alignment: .leading, spacing: 1) {
            Text(bookmark.title)
              .lineLimit(1)
            Text(subtitle)
              .font(.caption)
              .lineLimit(1)
              .foregroundStyle(.secondary)
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.format("Open %@", bookmark.title))
        Button(L10n.string("Edit"), systemImage: "pencil") { isEditing = true }
          .labelStyle(.iconOnly)
          .buttonStyle(.borderless)
          .foregroundStyle(.secondary)
          .help(L10n.string("Edit Bookmark"))
          .popover(isPresented: $isEditing, arrowEdge: .bottom) {
            BookmarkEditor(model: model, bookmark: bookmark) { isEditing = false }
          }
      }
      .padding(.vertical, 3)
      .padding(.horizontal, 6)
    }

    private var subtitle: String {
      var parts = [bookmark.displayHost]
      if let folderID = bookmark.folderID, let folder = model.library.folder(folderID) {
        parts.append(folder.name)
      }
      parts += bookmark.tags.map { "#\($0)" }
      return parts.joined(separator: " · ")
    }
  }

  // MARK: Editor

  private struct BookmarkEditor: View {
    let model: BookmarksModel
    let bookmark: Bookmark
    let dismiss: () -> Void

    @State private var title: String
    @State private var folderID: BookmarkFolder.ID?
    @State private var tags: String
    @State private var note: String
    @State private var error: String?

    init(model: BookmarksModel, bookmark: Bookmark, dismiss: @escaping () -> Void) {
      self.model = model
      self.bookmark = bookmark
      self.dismiss = dismiss
      _title = State(initialValue: bookmark.title)
      _folderID = State(initialValue: bookmark.folderID)
      _tags = State(initialValue: bookmark.tags.joined(separator: ", "))
      _note = State(initialValue: bookmark.note)
    }

    var body: some View {
      VStack(alignment: .leading, spacing: 8) {
        TextField(L10n.string("Title"), text: $title)
        Picker(L10n.string("Folder"), selection: $folderID) {
          Text(L10n.string("Unfiled")).tag(BookmarkFolder.ID?.none)
          ForEach(model.library.folders) { folder in
            Text(folder.name).tag(BookmarkFolder.ID?.some(folder.id))
          }
        }
        TextField(L10n.string("Tags, separated by commas"), text: $tags)
        TextField(L10n.string("Note"), text: $note, axis: .vertical)
          .lineLimit(2...4)
        Text(bookmark.url)
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(2)
          .textSelection(.enabled)
        if let error {
          Text(error).font(.caption).foregroundStyle(.orange)
        }
        HStack {
          Button(L10n.string("Delete"), role: .destructive, action: delete)
          Spacer()
          Button(L10n.string("Save"), action: save)
            .keyboardShortcut(.defaultAction)
        }
      }
      .textFieldStyle(.roundedBorder)
      .padding(12)
      .frame(width: 300)
    }

    private func save() {
      do {
        try model.update(
          bookmark.id,
          with: BookmarkEdit(
            title: title, folderID: folderID, tags: BookmarkText.parseTags(tags), note: note)
        )
        dismiss()
      } catch {
        self.error = L10n.string("Could not save the changes.")
      }
    }

    private func delete() {
      do {
        try model.deleteBookmark(bookmark.id)
        dismiss()
      } catch {
        self.error = L10n.string("Could not delete the bookmark.")
      }
    }
  }
#endif
