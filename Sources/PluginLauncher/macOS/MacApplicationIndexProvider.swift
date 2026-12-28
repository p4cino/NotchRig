#if os(macOS)
  import Foundation

  /// Lazily scans standard macOS application directories off the main actor.
  ///
  /// Never runs at `start()`; invoked only on first search, panel open, or explicit refresh.
  @MainActor
  final class MacApplicationIndexProvider: ApplicationIndexProvider {
    private static let searchDirectoryPaths: [String] = [
      "/Applications",
      "/System/Applications",
      "/System/Library/CoreServices/Applications",
    ]

    private var scanTask: Task<[LauncherApplication], Never>?

    func loadApplications() async -> [LauncherApplication] {
      scanTask?.cancel()
      let home = FileManager.default.homeDirectoryForCurrentUser.path
      let scanner = LauncherApplicationScanner(
        roots: Self.searchDirectoryPaths + [home + "/Applications"],
        symlinkAllowList: LauncherApplicationScanner.systemSymlinkAllowList(home: home))
      let task = Task.detached(priority: .userInitiated) {
        scanner.scan()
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
  }
#endif
