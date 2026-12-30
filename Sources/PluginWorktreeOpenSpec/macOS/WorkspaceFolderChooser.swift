#if os(macOS)
  import AppKit
  import DevHubCore
  import Foundation

  @MainActor
  enum WorkspaceFolderChooser {
    static func chooseDirectory(
      message: String,
      initialPath: String,
      canCreateDirectories: Bool
    ) -> String? {
      let panel = NSOpenPanel()
      panel.canChooseFiles = false
      panel.canChooseDirectories = true
      panel.allowsMultipleSelection = false
      panel.showsHiddenFiles = true
      panel.canCreateDirectories = canCreateDirectories
      panel.message = message
      panel.directoryURL = RepoMapping.existingDirectory(for: initialPath)
      guard panel.runModal() == .OK, let url = panel.url else { return nil }
      return RepoMapping.stripTrailingSlash(url.path(percentEncoded: false))
    }

    static func chooseFiles(
      message: String,
      for mapping: RepoMapping
    ) -> (added: [String], skippedCount: Int) {
      let panel = NSOpenPanel()
      panel.canChooseFiles = true
      panel.canChooseDirectories = false
      panel.allowsMultipleSelection = true
      panel.showsHiddenFiles = true
      panel.message = message
      panel.directoryURL = RepoMapping.existingDirectory(for: mapping.localRepoPath)
      guard panel.runModal() == .OK else { return ([], 0) }
      var added: [String] = []
      var skippedCount = 0
      for url in panel.urls {
        if let relative = mapping.relativeCopiedFilePath(for: url) {
          added.append(relative)
        } else {
          skippedCount += 1
        }
      }
      return (added: added, skippedCount: skippedCount)
    }
  }
#endif
