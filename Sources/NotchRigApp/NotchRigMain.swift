import NotchCore
import SwiftUI

#if !arch(arm64)
  #error("NotchRig supports Apple silicon only.")
#endif

@main
struct NotchRigMain: App {
  @NSApplicationDelegateAdaptor private var delegate: AppDelegate

  var body: some Scene {
    MenuBarExtra("NotchRig", systemImage: "rectangle.topthird.inset.filled") {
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
    Button(AppStrings.string("Quit NotchRig")) {
      NSApp.terminate(nil)
    }
    .keyboardShortcut("q")
  }
}
