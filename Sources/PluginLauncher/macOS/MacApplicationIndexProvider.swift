#if os(macOS)
  import Foundation

  /// Lazily scans standard macOS application directories off the main actor.
  ///
  /// Never runs at `start()`; invoked only on first search, panel open, or explicit refresh.
  @MainActor
  final class MacApplicationIndexProvider: ApplicationIndexProvider {
    private nonisolated static let maximumInfoPlistBytes = 512 * 1024
    private static let searchDirectoryPaths: [String] = [
      "/Applications",
      "/System/Applications",
      "/System/Library/CoreServices/Applications",
    ]

    private var scanTask: Task<[LauncherApplication], Never>?

    func loadApplications() async -> [LauncherApplication] {
      scanTask?.cancel()
      let homeApplications =
        FileManager.default.homeDirectoryForCurrentUser
        .appending(path: "Applications", directoryHint: .isDirectory)
        .path
      let roots = Self.searchDirectoryPaths + [homeApplications]
      let task = Task.detached(priority: .userInitiated) {
        Self.scan(roots: roots)
      }
      scanTask = task
      let apps = await task.value
      if scanTask == task {
        scanTask = nil
      }
      return apps
    }

    func cancel() {
      scanTask?.cancel()
      scanTask = nil
    }

    private nonisolated static func scan(roots: [String]) -> [LauncherApplication] {
      let fileManager = FileManager.default
      var seenPaths: Set<String> = []
      var results: [LauncherApplication] = []

      for root in roots {
        if Task.isCancelled { return [] }
        scanDirectory(
          URL(fileURLWithPath: root, isDirectory: true),
          remainingDepth: 2,
          fileManager: fileManager,
          seenPaths: &seenPaths,
          results: &results
        )
      }

      results.sort { lhs, rhs in
        let left = LauncherText.fold(lhs.name)
        let right = LauncherText.fold(rhs.name)
        return left == right ? lhs.path < rhs.path : left < right
      }
      return results
    }

    private nonisolated static func scanDirectory(
      _ directory: URL,
      remainingDepth: Int,
      fileManager: FileManager,
      seenPaths: inout Set<String>,
      results: inout [LauncherApplication]
    ) {
      guard remainingDepth > 0, !Task.isCancelled else { return }
      guard !isSymbolicLink(directory.path, fileManager: fileManager),
        let children = try? fileManager.contentsOfDirectory(
          at: directory,
          includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
          options: [.skipsHiddenFiles]
        )
      else {
        return
      }

      for child in children {
        if Task.isCancelled { return }
        guard !isSymbolicLink(child.path, fileManager: fileManager) else { continue }
        let values = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values?.isSymbolicLink != true, values?.isDirectory == true else { continue }

        if child.pathExtension.lowercased() == "app" {
          let path = child.path
          guard seenPaths.insert(path).inserted else { continue }
          let metadata = readBundleMetadata(at: child, fileManager: fileManager)
          let fallbackName = child.deletingPathExtension().lastPathComponent
          let name = LauncherText.title(metadata.displayName ?? fallbackName)
          guard !name.isEmpty else { continue }
          results.append(
            LauncherApplication(
              name: name,
              path: path,
              bundleIdentifier: metadata.bundleIdentifier
            )
          )
        } else if remainingDepth > 1 {
          scanDirectory(
            child,
            remainingDepth: remainingDepth - 1,
            fileManager: fileManager,
            seenPaths: &seenPaths,
            results: &results
          )
        }
      }
    }

    private nonisolated static func isSymbolicLink(_ path: String, fileManager: FileManager) -> Bool
    {
      guard let attributes = try? fileManager.attributesOfItem(atPath: path) else { return false }
      return (attributes[.type] as? FileAttributeType) == .typeSymbolicLink
    }

    private nonisolated static func readBundleMetadata(
      at appURL: URL,
      fileManager: FileManager
    ) -> (displayName: String?, bundleIdentifier: String?) {
      let plistURL =
        appURL
        .appending(path: "Contents", directoryHint: .isDirectory)
        .appending(path: "Info.plist", directoryHint: .notDirectory)
      guard let attributes = try? fileManager.attributesOfItem(atPath: plistURL.path),
        (attributes[.type] as? FileAttributeType) == .typeRegular,
        let size = attributes[.size] as? Int,
        size > 0,
        size <= maximumInfoPlistBytes,
        let data = try? Data(contentsOf: plistURL),
        let plist = try? PropertyListSerialization.propertyList(
          from: data, options: [], format: nil
        ) as? [String: Any]
      else {
        return (nil, nil)
      }
      let displayName =
        (plist["CFBundleDisplayName"] as? String)
        ?? (plist["CFBundleName"] as? String)
      let bundleID = plist["CFBundleIdentifier"] as? String
      return (displayName, bundleID)
    }
  }
#endif
