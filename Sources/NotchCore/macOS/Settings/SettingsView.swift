#if os(macOS)
  import SwiftUI

  /// The app's Settings window.
  public struct SettingsView<UpdatesContent: View>: View {
    private let hub: NotchHub
    private let updatesContent: UpdatesContent?

    public init(hub: NotchHub, @ViewBuilder updatesContent: () -> UpdatesContent) {
      self.hub = hub
      self.updatesContent = updatesContent()
    }

    public init(hub: NotchHub) where UpdatesContent == EmptyView {
      self.hub = hub
      self.updatesContent = nil
    }

    public var body: some View {
      TabView {
        Tab(NotchStrings.string("General"), systemImage: "gearshape") {
          GeneralSettingsView(hub: hub)
        }
        Tab(NotchStrings.string("Plugins"), systemImage: "puzzlepiece.extension") {
          PluginSettingsView(plugins: hub.plugins, externalPlugins: hub.externalPlugins)
        }
        if let updatesContent {
          Tab(NotchStrings.string("Updates"), systemImage: "arrow.triangle.2.circlepath") {
            updatesContent
          }
        }
      }
      .frame(width: 540, height: 520)
    }
  }
#endif
