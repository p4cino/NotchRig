import DevHubCore
import NotchPluginSDK

#if os(macOS)
  import SwiftUI
#endif

/// Lists the user's Jira tickets and starts agents on them.
public final class JiraPlugin: NotchPlugin {
  public static let manifest = PluginManifest(
    id: PluginID(DevHubPluginIDs.jira),
    name: L10n.string("Jira"),
    summary: L10n.string("Your assigned tickets, with a button that starts an AI agent on one."),
    category: .developer,
    systemImage: "checklist",
    isEnabledByDefault: false,
    permissions: [.keychain],
    tabGroup: .devHub
  )

  private(set) var model: JiraModel?
  private let hub: DevHub
  private let keychain: any KeychainStore
  private let http: any HTTPClient

  #if os(macOS)
    public convenience init(hub: DevHub) {
      self.init(hub: hub, keychain: SystemKeychain(), http: URLSessionHTTPClient())
    }
  #endif

  init(hub: DevHub, keychain: any KeychainStore, http: any HTTPClient) {
    self.hub = hub
    self.keychain = keychain
    self.http = http
  }

  public func start(context: PluginContext) {
    model = JiraModel(context: context, hub: hub, keychain: keychain, http: http)
  }

  public func stop() {
    model?.stop()
    model = nil
  }

  #if os(macOS)
    public func makeExpandedView() -> AnyView? {
      model.map { AnyView(JiraView(model: $0)) }
    }

    public func makeSettingsView() -> AnyView? {
      model.map { AnyView(JiraSettingsView(model: $0)) }
    }
  #endif
}
