import Foundation
import NotchPluginSDK
import Observation
import PluginKeychain

/// Coordinates `PluginCloudUpload`: lazy Keychain reads/writes, strict regular-file reading,
/// pinned HTTPS upload, share-link validation, cancellation, and Live Activity lifecycle.
///
/// Guarantees:
/// - NEVER touches Keychain or network at `start()`.
/// - Every late callback after `stop()` or cancellation is dropped via `isStopped` + `generation`.
/// - `stop()` synchronously cancels active HTTP sessions (`invalidateAndCancel()`).
@Observable
@MainActor
public final class CloudUploadModel {
  static let configurationKey = "configuration"
  static let activityKey = "cloud-upload"

  public var configuration: CloudUploadConfiguration {
    didSet {
      if configuration != oldValue {
        saveConfiguration()
      }
    }
  }

  public private(set) var isUploading = false
  public private(set) var activeFileName: String?
  public private(set) var lastResult: CloudUploadResult?
  public private(set) var notice: String?

  public var hasConfiguredSelectedProvider: Bool {
    configuration.configuredProviders.contains(configuration.selectedProvider)
  }

  @ObservationIgnored private let context: PluginContext
  @ObservationIgnored private let keychain: any KeychainStore
  @ObservationIgnored private let httpClient: any CloudUploadHTTPClient
  @ObservationIgnored private let fileReader: any CloudUploadFileReading
  @ObservationIgnored private let service: CloudUploadService
  @ObservationIgnored private let now: @MainActor @Sendable () -> Date
  @ObservationIgnored private var uploadTask: Task<Void, Never>?
  @ObservationIgnored private var generation: UInt64 = 0
  @ObservationIgnored private var isStopped = false

  init(
    context: PluginContext,
    keychain: any KeychainStore,
    httpClient: any CloudUploadHTTPClient,
    fileReader: any CloudUploadFileReading,
    now: @escaping @MainActor @Sendable () -> Date = { Date() }
  ) {
    self.context = context
    self.keychain = keychain
    self.httpClient = httpClient
    self.fileReader = fileReader
    self.service = CloudUploadService(client: httpClient)
    self.now = now
    self.configuration =
      context.preference(CloudUploadConfiguration.self, forKey: Self.configurationKey)
      ?? CloudUploadConfiguration()
    refreshCommands()
  }

  public func selectProvider(_ provider: CloudProviderID) {
    guard !isStopped, context.isActive else { return }
    configuration.selectedProvider = provider
    notice = nil
  }

  public func saveToken(_ rawToken: String, for provider: CloudProviderID) async -> Bool {
    guard !isStopped, context.isActive else { return false }
    guard let validated = CloudUploadTokenValidator.validate(rawToken) else {
      notice = CloudUploadError.invalidTokenFormat.description
      return false
    }

    let expectedGeneration = generation
    let allowed: Bool
    do {
      allowed = try await context.requestAccess(to: .keychain) { [keychain] in
        try await keychain.setSecret(validated, for: provider.keychainItem)
        return true
      }
    } catch PluginContextError.inactive, is CancellationError {
      return false
    } catch {
      guard !isStopped, context.isActive, generation == expectedGeneration else { return false }
      notice = CloudUploadError.keychain.description
      return false
    }

    guard !isStopped, context.isActive, generation == expectedGeneration, allowed else {
      return false
    }
    configuration.configuredProviders.insert(provider)
    notice = "Saved \(provider.title) OAuth token in Keychain."
    return true
  }

  public func removeToken(for provider: CloudProviderID) async {
    guard !isStopped, context.isActive else { return }
    let expectedGeneration = generation
    do {
      _ = try await context.requestAccess(to: .keychain) { [keychain] in
        try await keychain.removeSecret(for: provider.keychainItem)
        return true
      }
    } catch PluginContextError.inactive, is CancellationError {
      return
    } catch {
      guard !isStopped, context.isActive, generation == expectedGeneration else { return }
      notice = CloudUploadError.keychain.description
      return
    }

    guard !isStopped, context.isActive, generation == expectedGeneration else { return }
    configuration.configuredProviders.remove(provider)
    notice = "Removed \(provider.title) OAuth token."
  }

  /// Entry point for dropped files from `FileDropReceiver`.
  public func handleDroppedFiles(_ urls: [URL]) {
    guard !isStopped, context.isActive else { return }
    guard urls.count == 1, let url = urls.first else {
      notice = "Drop a single supported file to upload."
      return
    }
    let ext = url.pathExtension.lowercased()
    guard !url.hasDirectoryPath, CloudUploadConstants.supportedFileExtensions.contains(ext) else {
      notice = CloudUploadError.unsupportedFileType.description
      return
    }
    startUpload(of: url)
  }

  public func startUpload(of url: URL) {
    guard !isStopped, context.isActive else { return }
    if isUploading {
      notice = CloudUploadError.uploadInProgress.description
      return
    }

    let provider = configuration.selectedProvider
    guard configuration.configuredProviders.contains(provider) else {
      notice = CloudUploadError.notConfigured(provider).description
      return
    }

    generation &+= 1
    let activeGeneration = generation
    isUploading = true
    activeFileName = url.lastPathComponent
    notice = nil
    publishUploadingActivity(fileName: url.lastPathComponent, provider: provider)
    refreshCommands()

    uploadTask = context.run { [weak self] in
      await self?.performUpload(url: url, provider: provider, activeGeneration: activeGeneration)
    }
  }

  public func cancelUpload() {
    guard isUploading else { return }
    generation &+= 1
    uploadTask?.cancel()
    uploadTask = nil
    httpClient.cancelAll()
    isUploading = false
    activeFileName = nil
    notice = CloudUploadError.cancelled.description
    context.endActivity(key: Self.activityKey)
    refreshCommands()
  }

  public func stop() {
    isStopped = true
    generation &+= 1
    uploadTask?.cancel()
    uploadTask = nil
    httpClient.cancelAll()
    isUploading = false
    activeFileName = nil
    context.endActivity(key: Self.activityKey)
    context.setCommands([])
  }

  private func performUpload(
    url: URL,
    provider: CloudProviderID,
    activeGeneration: UInt64
  ) async {
    defer {
      if !isStopped && generation == activeGeneration {
        isUploading = false
        activeFileName = nil
        uploadTask = nil
        context.endActivity(key: Self.activityKey)
        refreshCommands()
      }
    }

    // 1. Lazy Keychain read gated by context.requestAccess(to: .keychain).
    var token: String?
    do {
      let granted = try await context.requestAccess(to: .keychain) { [keychain] in
        token = try await keychain.secret(for: provider.keychainItem)
        return true
      }
      guard granted else { return }
    } catch PluginContextError.inactive, is CancellationError {
      return
    } catch {
      guard isCurrent(activeGeneration) else { return }
      notice = CloudUploadError.keychain.description
      return
    }

    guard isCurrent(activeGeneration) else { return }
    guard let token, let validatedToken = CloudUploadTokenValidator.validate(token) else {
      configuration.configuredProviders.remove(provider)
      notice = CloudUploadError.notConfigured(provider).description
      return
    }

    // 2. Read regular file safely off MainActor with symlink refusal + 100 MiB cap.
    let payload: CloudUploadFilePayload
    do {
      payload = try await fileReader.readRegularFile(
        at: url,
        maxBytes: CloudUploadConstants.maxFileBytes
      )
    } catch is CancellationError {
      return
    } catch let error as CloudUploadError {
      guard isCurrent(activeGeneration) else { return }
      notice = error.description
      return
    } catch {
      guard isCurrent(activeGeneration) else { return }
      notice = CloudUploadError.fileUnreadable.description
      return
    }

    guard isCurrent(activeGeneration) else { return }
    activeFileName = payload.fileName
    publishUploadingActivity(fileName: payload.fileName, provider: provider)

    // 3. Upload & validate share URL.
    do {
      let result = try await service.upload(
        payload: payload,
        to: provider,
        token: validatedToken,
        now: now()
      )
      guard isCurrent(activeGeneration) else { return }
      lastResult = result
      notice = "Uploaded \(result.fileName) to \(provider.title)."
    } catch CloudUploadError.cancelled, is CancellationError {
      return
    } catch let error as CloudUploadError {
      guard isCurrent(activeGeneration) else { return }
      notice = error.description
    } catch {
      guard isCurrent(activeGeneration) else { return }
      notice = CloudUploadError.network.description
    }
  }

  private func isCurrent(_ expectedGeneration: UInt64) -> Bool {
    !isStopped && context.isActive && generation == expectedGeneration && !Task.isCancelled
  }

  private func publishUploadingActivity(fileName: String, provider: CloudProviderID) {
    context.publish(
      LiveActivity(
        key: Self.activityKey,
        title: "Uploading to \(provider.title)",
        systemImage: "icloud.and.arrow.up",
        content: .text(fileName),
        priority: .standard,
        action: LiveActivity.Action(title: "Cancel", commandKey: "cloud-upload.cancel")
      )
    )
  }

  private func refreshCommands() {
    var commands: [PluginCommand] = []
    if isUploading {
      commands.append(
        PluginCommand(
          key: "cloud-upload.cancel",
          title: "Cancel Cloud Upload",
          keywords: ["cloud", "upload", "cancel", "stop"],
          systemImage: "xmark.circle"
        ) { [weak self] in
          self?.cancelUpload()
        }
      )
    }
    context.setCommands(commands)
  }

  private func saveConfiguration() {
    do {
      try context.setPreference(configuration, forKey: Self.configurationKey)
    } catch PluginContextError.inactive {
      // Settings view can emit one final update during teardown.
    } catch {
      assertionFailure("CloudUploadConfiguration must be encodable: \(error)")
    }
  }
}
