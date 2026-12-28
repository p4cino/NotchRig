#if os(macOS)
  import AppKit
  import Foundation

  /// Opens the provider's sign-in page in the default browser. Called only when the user presses
  /// Connect, and only for an HTTPS URL.
  @MainActor
  final class WorkspaceCloudOAuthBrowserOpener: CloudOAuthBrowserOpening {
    func open(_ url: URL) -> Bool {
      guard url.scheme?.lowercased() == "https" else { return false }
      return NSWorkspace.shared.open(url)
    }
  }
#endif
