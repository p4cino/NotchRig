import Foundation
import NotchPluginSDK
import PluginKeychain

#if os(macOS)
  import SwiftUI
#endif

/// Quick single-file drag-to-notch uploader for Google Drive and Dropbox using user-supplied OAuth
/// tokens stored exclusively in the Keychain.
public final class CloudUploadPlugin: NotchPlugin, FileDropReceiver {
  public static let manifest = PluginManifest(
    id: PluginID("dev.notchhub.cloud-upload"),
    name: "Cloud Upload",
    shortName: "Upload",
    summary: "Upload a dropped file to Google Drive or Dropbox and get a validated share link.",
    category: .productivity,
    systemImage: "icloud.and.arrow.up",
    isEnabledByDefault: true,
    permissions: [.keychain]
  )

  private(set) var model: CloudUploadModel?
  private let keychain: any KeychainStore
  private let httpClient: any CloudUploadHTTPClient
  private let fileReader: any CloudUploadFileReading
  private let now: @MainActor @Sendable () -> Date

  #if os(macOS)
    public convenience init() {
      self.init(
        keychain: SystemKeychain(),
        httpClient: URLSessionCloudUploadHTTPClient(),
        fileReader: POSIXCloudUploadFileReader(),
        now: { Date() }
      )
    }
  #endif

  init(
    keychain: any KeychainStore,
    httpClient: any CloudUploadHTTPClient,
    fileReader: any CloudUploadFileReading,
    now: @escaping @MainActor @Sendable () -> Date = { Date() }
  ) {
    self.keychain = keychain
    self.httpClient = httpClient
    self.fileReader = fileReader
    self.now = now
  }

  public func start(context: PluginContext) {
    model = CloudUploadModel(
      context: context,
      keychain: keychain,
      httpClient: httpClient,
      fileReader: fileReader,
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
      title: "Cloud Upload",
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
