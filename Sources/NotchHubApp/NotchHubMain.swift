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
      MenuBarContent(
        openCommandPalette: delegate.openCommandPalette,
        openSettings: delegate.openSettings,
        updater: delegate.updater
      )
    }
    .commands {
      CommandGroup(replacing: .appSettings) {
        Button(AppStrings.string("Settings…"), action: delegate.openSettings)
          .keyboardShortcut(",")
      }
    }
  }
}

private struct MenuBarContent: View {
  let openCommandPalette: () -> Void
  let openSettings: () -> Void
  let updater: SparkleUpdateController

  var body: some View {
    Button(AppStrings.string("Command Palette"), action: openCommandPalette)
    Button(AppStrings.string("Settings…"), action: openSettings)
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
