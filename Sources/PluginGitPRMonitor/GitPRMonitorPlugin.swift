import DevHubCore
import Foundation
import NotchPluginSDK

#if os(macOS)
  import AppKit
  import SwiftUI
#endif

/// Shows open pull or merge requests and their CI status from GitHub or GitLab, and puts failing
/// checks and new review requests in the notch.
public final class GitPRMonitorPlugin: NotchPlugin {
  public static let manifest = PluginManifest(
    id: PluginID("dev.notchhub.gitprmonitor"),
    name: L10n.string("Pull Requests"),
    shortName: L10n.string("PRs"),
    summary: L10n.string(
      "Your open GitHub or GitLab pull/merge requests, CI status and review requests."),
    category: .developer,
    systemImage: "arrow.triangle.pull",
    isEnabledByDefault: false,
    permissions: [.keychain],
    tabGroup: .devHub
  )

  private(set) var model: PRMonitorModel?
  private let keychain: any KeychainStore
  private let makeProvider: PRMonitorModel.ProviderFactory
  private let clock: PollClock
  private let opener: PRMonitorModel.URLOpener

  #if os(macOS)
    public convenience init() {
      self.init(
        keychain: SystemKeychain(),
        makeProvider: { token, options in
          switch options.provider {
          case .github:
            GitHubProvider(token: token, http: URLSessionPRHTTPClient(), options: options)
          case .gitlab:
            GitLabProvider(
              token: token,
              baseURL: options.gitlabBaseURL.isEmpty ? nil : URL(string: options.gitlabBaseURL),
              http: URLSessionPRHTTPClient(maxResponseBytes: GitLabProvider.maximumResponseBytes),
              options: options)
          }
        },
        clock: .system,
        opener: { NSWorkspace.shared.open($0) }
      )
    }
  #endif

  init(
    keychain: any KeychainStore,
    makeProvider: @escaping PRMonitorModel.ProviderFactory,
    clock: PollClock,
    opener: @escaping PRMonitorModel.URLOpener
  ) {
    self.keychain = keychain
    self.makeProvider = makeProvider
    self.clock = clock
    self.opener = opener
  }

  public func start(context: PluginContext) {
    let model = PRMonitorModel(
      context: context, keychain: keychain, makeProvider: makeProvider, clock: clock,
      opener: opener)
    self.model = model
    model.begin()
  }

  public func stop() {
    model?.shutDown()
    model = nil
  }

  #if os(macOS)
    public func makeExpandedView() -> AnyView? {
      model.map { AnyView(PRMonitorView(model: $0)) }
    }

    public func makeSettingsView() -> AnyView? {
      model.map { AnyView(PRMonitorSettingsView(model: $0)) }
    }
  #endif
}
