import Foundation
import NotchPluginSDK
import OAuthLoopback
import PluginKeychain

#if os(macOS)
  import SwiftUI
#endif

/// Quick single-file drag-to-notch uploader for Google Drive and Dropbox. The user connects their
/// own OAuth client (Authorization Code + PKCE, loopback redirect) or pastes a token by hand; the
/// tokens are stored exclusively in the Keychain.
public final class CloudUploadPlugin: NotchPlugin, FileDropReceiver {
  public static let manifest = PluginManifest(
    id: PluginID("dev.notchrig.cloud-upload"),
    name: L10n.string("Cloud Upload"),
    shortName: L10n.string("Upload"),
    summary: L10n.string(
      "Upload a dropped file to Google Drive or Dropbox and get a validated share link."),
    category: .productivity,
    systemImage: "icloud.and.arrow.up",
    isEnabledByDefault: false,
    permissions: [.keychain],
    tabGroup: .files
  )

  private(set) var model: CloudUploadModel?
  private let keychain: any KeychainStore
  private let httpClient: any CloudUploadHTTPClient
  private let fileReader: any CloudUploadFileReading
  private let redirectListener: any OAuthLoopbackListening
  private let browser: any CloudOAuthBrowserOpening
  private let random: any CloudOAuthRandomSource
  private let sleep: CloudOAuthFlow.Sleeper
  private let now: @MainActor @Sendable () -> Date

  #if os(macOS)
    public convenience init() {
      self.init(
        keychain: SystemKeychain(),
        httpClient: URLSessionCloudUploadHTTPClient(),
        fileReader: POSIXCloudUploadFileReader(),
        redirectListener: NetworkOAuthLoopbackListener(
          unavailable: CloudUploadError.oauthListenerFailed),
        browser: WorkspaceCloudOAuthBrowserOpener(),
        now: { Date() }
      )
    }
  #endif

  init(
    keychain: any KeychainStore,
    httpClient: any CloudUploadHTTPClient,
    fileReader: any CloudUploadFileReading,
    redirectListener: any OAuthLoopbackListening = CloudOAuthUnavailableListener(),
    browser: any CloudOAuthBrowserOpening = CloudOAuthUnavailableBrowser(),
    random: any CloudOAuthRandomSource = CloudOAuthSystemRandomSource(),
    sleep: @escaping CloudOAuthFlow.Sleeper = { try await Task.sleep(for: $0) },
    now: @escaping @MainActor @Sendable () -> Date = { Date() }
  ) {
    self.keychain = keychain
    self.httpClient = httpClient
    self.fileReader = fileReader
    self.redirectListener = redirectListener
    self.browser = browser
    self.random = random
    self.sleep = sleep
    self.now = now
  }

  public func start(context: PluginContext) {
    model = CloudUploadModel(
      context: context,
      keychain: keychain,
      httpClient: httpClient,
      fileReader: fileReader,
      redirectListener: redirectListener,
      browser: browser,
      random: random,
      sleep: sleep,
      now: now
    )
  }

  public func stop() {
    model?.stop()
    model = nil
  }

  /// Narrow offer: single common document/image/media/archive file only — never `.anything`.
  public var fileDropOffer: FileDropOffer {
    FileDropOffer(
      title: L10n.string("Cloud Upload"),
      systemImage: "icloud.and.arrow.up",
      accepted: .fileExtensions(CloudUploadConstants.supportedFileExtensions),
      maximumFileCount: 1,
      requiresChooser: true
    )
  }

  public func receiveDroppedFiles(_ urls: [URL]) {
    model?.handleDroppedFiles(urls)
  }

  #if os(macOS)
    public func makeExpandedView() -> AnyView? {
      model.map { AnyView(CloudUploadView(model: $0)) }
    }

    public func makeSettingsView() -> AnyView? {
      model.map { AnyView(CloudUploadSettingsView(model: $0)) }
    }
  #endif
}
