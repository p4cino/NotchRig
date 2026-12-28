#if os(macOS)
  import AppKit
  import SwiftUI

  /// Shows the onboarding in its own window: once on a first run, and again whenever the user opens
  /// it from Settings. Closing the window counts as Skip, so plugin activation never stays deferred.
  @MainActor
  public final class OnboardingWindowController: NSObject, NSWindowDelegate {
    private let hub: NotchHub
    private var window: NSWindow?
    private var controller: OnboardingController?

    public init(hub: NotchHub) {
      self.hub = hub
    }

    /// Opens the window, or brings the open one to the front.
    public func present() {
      if let window {
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        return
      }
      let controller = hub.makeOnboardingController()
      let view = OnboardingView(controller: controller) { [weak self] in self?.window?.close() }
      let window = NSWindow(contentViewController: NSHostingController(rootView: view))
      window.title = NotchStrings.string("Welcome to Notch Hub")
      window.styleMask = [.titled, .closable]
      window.isReleasedWhenClosed = false
      window.delegate = self
      window.center()
      self.controller = controller
      self.window = window
      NSApp.activate()
      window.makeKeyAndOrderFront(nil)
    }

    public func windowWillClose(_ notification: Notification) {
      // Done and Skip have finished it already, so this only matters for the close button.
      controller?.skip()
      controller = nil
      window = nil
    }
  }
#endif
