#if os(macOS)
  import SwiftUI

  /// The app's Settings window.
  public struct SettingsView<UpdatesContent: View>: View {
    private let hub: NotchRig
    private let updatesContent: UpdatesContent?
    @Bindable private var navigation: SettingsNavigation

    public init(hub: NotchRig, @ViewBuilder updatesContent: () -> UpdatesContent) {
      self.hub = hub
      self.updatesContent = updatesContent()
      _navigation = Bindable(hub.settingsNavigation)
    }

    public init(hub: NotchRig) where UpdatesContent == EmptyView {
      self.hub = hub
      self.updatesContent = nil
      _navigation = Bindable(hub.settingsNavigation)
    }

    public var body: some View {
      TabView(selection: $navigation.selectedTab) {
        Tab(NotchStrings.string("General"), systemImage: "gearshape", value: SettingsTab.general) {
          GeneralSettingsView(hub: hub)
        }
        Tab(
          NotchStrings.string("Plugins"), systemImage: "puzzlepiece.extension",
          value: SettingsTab.plugins
        ) {
          PluginSettingsView(
            plugins: hub.plugins,
            externalPlugins: hub.externalPlugins,
            navigation: navigation
          )
        }
        if let updatesContent {
          Tab(
            NotchStrings.string("Updates"), systemImage: "arrow.triangle.2.circlepath",
            value: SettingsTab.updates
          ) {
            updatesContent
          }
        }
      }
      .frame(width: 540, height: 520)
    }
  }
#endif
