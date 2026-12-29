import NotchPluginSDK

#if os(macOS)
  import SwiftUI
#endif

/// Saves the active tab of Safari, Chrome, Arc or Brave, organizes it with folders, tags and a
/// note, and finds it again from the notch or the Command Palette.
///
/// Reading a tab needs Automation permission for that browser. It is requested only when the
/// user presses Connect, and only for a browser that is already running. The plugin makes no
/// network request and reads no page: it keeps the address and title the browser reports.
public final class BookmarksPlugin: NotchPlugin {
  public static let manifest = PluginManifest(
    id: PluginID("dev.notchhub.bookmarks"),
    name: L10n.string("Bookmarks"),
    summary: L10n.string("Save the active browser tab to the notch and find it again."),
    category: .productivity,
    systemImage: "bookmark",
    isEnabledByDefault: false,
    permissions: [.automation],
    tabGroup: .tools
  )

  /// The plugin's Command Palette actions. This is its whole outside contract: other features,
  /// such as voice capture, reach it through these commands and nothing else.
  public enum CommandKey {
    /// Saves the active tab of the chosen browser.
    public static let saveCurrentTab = "save-current-tab"
    /// Present only while a save is waiting for the user to allow Automation.
    public static let connect = "connect"
    /// Prefix of the key of each bookmark command. Performing one opens the bookmark.
    public static let bookmarkPrefix = "open."
  }

  private(set) var model: BookmarksModel?
  private let makeServices: @MainActor () -> BookmarksServices

  init(services makeServices: @escaping @MainActor () -> BookmarksServices) {
    self.makeServices = makeServices
  }

  public func start(context: PluginContext) {
    model = BookmarksModel(context: context, services: makeServices())
  }

  public func stop() {
    model?.stop()
    model = nil
  }

  #if os(macOS)
    public convenience init() {
      self.init(services: {
        BookmarksServices(
          store: FileBookmarkStore(),
          automation: MacBrowserAutomation(),
          opener: MacBookmarkOpener(),
          now: { Date() },
          makeID: { UUID() },
          sleep: { try await Task.sleep(for: .seconds($0)) }
        )
      })
    }

    public func makeExpandedView() -> AnyView? {
      model.map { AnyView(BookmarksView(model: $0)) }
    }

    public func makeSettingsView() -> AnyView? {
      model.map { AnyView(BookmarksSettingsView(model: $0)) }
    }
  #endif
}
