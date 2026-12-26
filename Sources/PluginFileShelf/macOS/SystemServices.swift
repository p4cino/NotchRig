#if canImport(AppKit)
  import AppKit

  extension FileShelfServices {
    @MainActor static var system: Self {
      Self(
        archive: ZipArchiveService(),
        airDrop: SystemAirDropService(),
        workspace: SystemWorkspaceService()
      )
    }
  }

  @MainActor
  final class SystemAirDropService: AirDropService {
    /// Keeps the service alive while its window is open.
    private var current: NSSharingService?

    func share(_ files: [URL]) -> Bool {
      guard
        let service = NSSharingService(named: .sendViaAirDrop),
        service.canPerform(withItems: files)
      else { return false }
      current = service
      // A menu bar app is never frontmost, so the window would open behind the current app.
      NSApp.activate()
      service.perform(withItems: files)
      return true
    }
  }

  struct SystemWorkspaceService: WorkspaceService {
    func open(_ folder: URL) -> Bool {
      NSWorkspace.shared.open(folder)
    }

    func chooseFolders() async -> [URL] {
      guard !Task.isCancelled else { return [] }
      let panel = NSOpenPanel()
      panel.canChooseFiles = false
      panel.canChooseDirectories = true
      panel.allowsMultipleSelection = true
      panel.prompt = "Pin"
      NSApp.activate()
      let response = await withTaskCancellationHandler {
        await panel.begin()
      } onCancel: {
        Task { @MainActor in panel.cancel(nil) }
      }
      return response == .OK ? panel.urls : []
    }
  }
#endif
