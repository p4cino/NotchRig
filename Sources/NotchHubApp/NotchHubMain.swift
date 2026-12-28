import NotchCore
import SwiftUI

#if !arch(arm64)
  #error("Notch Hub supports Apple silicon only.")
#endif

@main
struct NotchHubMain: App {
  @NSApplicationDelegateAdaptor private var delegate: AppDelegate

  var body: some Scene {
    MenuBarExtra("Notch Hub", systemImage: "rectangle.topthird.inset.filled") {
      MenuBarContent(openCommandPalette: delegate.openCommandPalette, updater: delegate.updater)
    }
    Settings {
      SettingsView(hub: delegate.hub) {
        UpdatesSettingsView(updater: delegate.updater)
      }
    }
  }
}

private struct MenuBarContent: View {
  let openCommandPalette: () -> Void
  let updater: SparkleUpdateController

  @Environment(\.openSettings) private var openSettings

  var body: some View {
    Button(AppStrings.string("Command Palette"), action: openCommandPalette)
    Button(AppStrings.string("Settings…")) {
      // A menu bar app is never frontmost, so its window would open behind the current app.
      NSApp.activate()
      openSettings()
    }
    .keyboardShortcut(",")
    Button(AppStrings.string("Check for Updates…"), action: updater.checkForUpdates)
      .disabled(!updater.canCheckForUpdates)
    Divider()
    Button(AppStrings.string("Quit Notch Hub")) {
      NSApp.terminate(nil)
    }
    .keyboardShortcut("q")
  }
}
