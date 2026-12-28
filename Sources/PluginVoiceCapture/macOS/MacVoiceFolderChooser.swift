#if os(macOS)
  import AppKit

  /// Lets the user pick the folder an agent works in. It opens only after a button press.
  @MainActor
  final class MacVoiceFolderChooser: VoiceFolderChooser {
    func chooseFolder() async -> URL? {
      guard !Task.isCancelled else { return nil }
      let panel = NSOpenPanel()
      panel.canChooseFiles = false
      panel.canChooseDirectories = true
      panel.allowsMultipleSelection = false
      panel.prompt = "Choose"
      NSApp.activate()
      let response = await withTaskCancellationHandler {
        await panel.begin()
      } onCancel: {
        Task { @MainActor in panel.cancel(nil) }
      }
      return response == .OK ? panel.url : nil
    }
  }
#endif
