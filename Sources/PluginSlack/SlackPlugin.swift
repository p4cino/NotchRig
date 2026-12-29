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
    name: L10n.string("Slack"),
    summary: L10n.string(
      "Unread Slack mentions, and your Slack status and presence, with a token you create."),
    category: .communication,
    systemImage: "text.bubble",
    isEnabledByDefault: false,
    permissions: [.keychain],
    tabGroup: .calls
  )

  private(set) var model: SlackModel?
  private let keychain: any KeychainStore
  private let service: any SlackService
  private let clock: SlackClock
  private let isInCall: SlackCallSignal

  #if os(macOS)
    /// `isInCall` reports whether a call is on, or `nil` when nothing can tell. The app wires it to
    /// the Meeting Status plugin, because a plugin cannot import another plugin. It is read only
    /// when the user turned on the call status, and inside an observation, so nothing polls.
    public convenience init(isInCall: @escaping @MainActor @Sendable () -> Bool? = { nil }) {
      self.init(
        keychain: SystemKeychain(),
        service: SlackWebAPI(http: URLSessionSlackHTTPClient()), clock: .system,
        isInCall: isInCall)
    }
  #endif

  init(
    keychain: any KeychainStore, service: any SlackService, clock: SlackClock,
    isInCall: @escaping SlackCallSignal = { nil }
  ) {
    self.keychain = keychain
    self.service = service
    self.clock = clock
    self.isInCall = isInCall
  }

  public func start(context: PluginContext) {
    let model = SlackModel(
      context: context, keychain: keychain, service: service, clock: clock, isInCall: isInCall)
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
