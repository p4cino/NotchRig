#if os(macOS)
  import AppKit

  @MainActor
  final class MacBookmarkOpener: BookmarkOpener {
    private static let automationSettings = URL(
      string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")

    func open(_ url: URL) -> Bool {
      // The model validates already; this is the last gate before the system opens anything.
      guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
        return false
      }
      return NSWorkspace.shared.open(url)
    }

    func openAutomationSettings() {
      guard let url = Self.automationSettings else { return }
      NSWorkspace.shared.open(url)
    }
  }
#endif
