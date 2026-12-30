#if os(macOS)
  import AppKit
  import SwiftUI

  /// Owns the single Settings window so both the menu bar item and plugins (via `NotchHub`) can
  /// open and focus specific sections reliably.
  @MainActor
  public final class SettingsWindowController<UpdatesContent: View>: NSObject, NSWindowDelegate {
    private let frameAutosaveName = "NotchHubSettingsWindow"

    private let hub: NotchHub
    private let updatesContent: () -> UpdatesContent
    private var window: NSWindow?

    public init(hub: NotchHub, @ViewBuilder updatesContent: @escaping () -> UpdatesContent) {
      self.hub = hub
      self.updatesContent = updatesContent
    }

    /// Opens the Settings window, or brings the open one to the front.
    public func present() {
      if let window {
        if window.isMiniaturized {
          window.deminiaturize(nil)
        }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        return
      }
      let view = SettingsView(hub: hub, updatesContent: updatesContent)
      let window = NSWindow(contentViewController: NSHostingController(rootView: view))
      window.title = NotchStrings.string("Settings")
      window.styleMask = [.titled, .closable, .miniaturizable]
      window.isReleasedWhenClosed = false
      window.delegate = self
      if !window.setFrameUsingName(frameAutosaveName) {
        window.center()
      }
      window.setFrameAutosaveName(frameAutosaveName)
      self.window = window
      NSApp.activate()
      window.makeKeyAndOrderFront(nil)
    }

    public func windowWillClose(_ notification: Notification) {
      hub.settingsNavigation.dismiss()
      window = nil
    }
  }
#endif
