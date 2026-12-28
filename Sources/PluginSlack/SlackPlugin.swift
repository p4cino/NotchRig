import NotchPluginSDK
import PluginKeychain

#if os(macOS)
  import SwiftUI
#endif

/// Slack mentions and your Slack status, from a user token you create yourself.
///
/// No Slack app of ours, no bot, no server: the plugin calls the Slack Web API at
/// `https://slack.com/api/` with a token in the Keychain, and only after the user opened the tab
/// or turned mention alerts on. See `SlackWebAPI` for the exact calls and scopes.
public final class SlackPlugin: NotchPlugin {
  public static let manifest = PluginManifest(
    id: PluginID("dev.notchhub.slack"),
    name: "Slack",
    summary: "Unread Slack mentions, and your Slack status and presence, with a token you create.",
    category: .communication,
    systemImage: "text.bubble",
    isEnabledByDefault: true,
    permissions: [.keychain]
  )

  private(set) var model: SlackModel?
  private let keychain: any KeychainStore
  private let service: any SlackService
  private let clock: SlackClock

  #if os(macOS)
    public convenience init() {
      self.init(
        keychain: SystemKeychain(),
        service: SlackWebAPI(http: URLSessionSlackHTTPClient()), clock: .system)
    }
  #endif

  init(keychain: any KeychainStore, service: any SlackService, clock: SlackClock) {
    self.keychain = keychain
    self.service = service
    self.clock = clock
  }

  public func start(context: PluginContext) {
    let model = SlackModel(context: context, keychain: keychain, service: service, clock: clock)
    self.model = model
    model.begin()
  }

  public func stop() {
    model?.shutDown()
    model = nil
  }

  #if os(macOS)
    public func makeExpandedView() -> AnyView? {
      model.map { AnyView(SlackView(model: $0)) }
    }

    public func makeSettingsView() -> AnyView? {
      model.map { AnyView(SlackSettingsView(model: $0)) }
    }
  #endif
}
