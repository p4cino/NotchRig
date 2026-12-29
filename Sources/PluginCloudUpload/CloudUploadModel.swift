import Foundation
import NotchPluginSDK
import OAuthLoopback
import Observation
import PluginKeychain

/// Coordinates `PluginCloudUpload`: lazy Keychain reads/writes, strict regular-file reading,
/// pinned HTTPS upload, share-link validation, cancellation, and Live Activity lifecycle.
///
/// Guarantees:
/// - NEVER touches Keychain or network at `start()`.
/// - Every late callback after `stop()` or cancellation is dropped via `isStopped` + `generation`.
/// - `stop()` synchronously cancels active HTTP sessions (`invalidateAndCancel()`) and closes the
///   OAuth loopback listener.
/// - The browser, the listener and the OAuth network calls run only after the user pressed Connect.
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
  /// The provider whose browser sign-in is running, if any.
  public private(set) var connectingProvider: CloudProviderID?

  public var hasConfiguredSelectedProvider: Bool {
    configuration.hasCredential(for: configuration.selectedProvider)
  }

  @ObservationIgnored private let context: PluginContext
  @ObservationIgnored private let keychain: any KeychainStore
  @ObservationIgnored private let httpClient: any CloudUploadHTTPClient
  @ObservationIgnored private let fileReader: any CloudUploadFileReading
  @ObservationIgnored private let service: CloudUploadService
  @ObservationIgnored private let authorizer: CloudOAuthAuthorizer
  @ObservationIgnored private let oauthFlow: CloudOAuthFlow
  @ObservationIgnored private(set) var connectTask: Task<Void, Never>?
  @ObservationIgnored private var connectGeneration: UInt64 = 0
  @ObservationIgnored private let now: @MainActor @Sendable () -> Date
  @ObservationIgnored private var uploadTask: Task<Void, Never>?
  @ObservationIgnored private var generation: UInt64 = 0
  @ObservationIgnored private var isStopped = false

  init(
    context: PluginContext,
    keychain: any KeychainStore,
    httpClient: any CloudUploadHTTPClient,
    fileReader: any CloudUploadFileReading,
    redirectListener: any OAuthLoopbackListening = CloudOAuthUnavailableListener(),
    browser: any CloudOAuthBrowserOpening = CloudOAuthUnavailableBrowser(),
    random: any CloudOAuthRandomSource = CloudOAuthSystemRandomSource(),
    sleep: @escaping CloudOAuthFlow.Sleeper = { try await Task.sleep(for: $0) },
    now: @escaping @MainActor @Sendable () -> Date = { Date() }
  ) {
    self.context = context
    self.keychain = keychain
    self.httpClient = httpClient
    self.fileReader = fileReader
    self.service = CloudUploadService(client: httpClient)
    let oauthClient = CloudOAuthClient(http: httpClient)
    self.authorizer = CloudOAuthAuthorizer(keychain: keychain, client: oauthClient)
    self.oauthFlow = CloudOAuthFlow(
      client: oauthClient, listener: redirectListener, browser: browser, random: random,
      sleep: sleep)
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
    notice = L10n.format("Saved %@ OAuth token in Keychain.", provider.title)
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
    notice = L10n.format("Removed %@ OAuth token.", provider.title)
  }

  /// Entry point for dropped files from `FileDropReceiver`.
  public func handleDroppedFiles(_ urls: [URL]) {
    guard !isStopped, context.isActive else { return }
    guard urls.count == 1, let url = urls.first else {
      notice = L10n.string("Drop a single supported file to upload.")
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

    guard connectingProvider == nil else {
      notice = CloudUploadError.oauthBusy.description
      return
    }

    let provider = configuration.selectedProvider
    guard configuration.hasCredential(for: provider) else {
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
    connectGeneration &+= 1
    connectTask?.cancel()
    connectTask = nil
    oauthFlow.cancelActive()
    connectingProvider = nil
    uploadTask?.cancel()
    uploadTask = nil
    httpClient.cancelAll()
    isUploading = false
    activeFileName = nil
    context.endActivity(key: Self.activityKey)
    context.setCommands([])
  }

  // MARK: OAuth connection (user-initiated only)

  /// Starts the browser sign-in for `provider` with the user's own client ID. Nothing is opened,
  /// bound or sent before this is called.
  public func connect(
    _ provider: CloudProviderID,
    clientID rawClientID: String,
    clientSecret rawClientSecret: String? = nil
  ) {
    guard !isStopped, context.isActive else { return }
    guard connectingProvider == nil, !isUploading else {
      notice = CloudUploadError.oauthBusy.description
      return
    }
    guard let clientID = CloudOAuthClientIDValidator.validate(rawClientID) else {
      notice =
        rawClientID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        ? CloudUploadError.oauthClientIDMissing(provider).description
        : CloudUploadError.oauthInvalidClientID.description
      return
    }
    var clientSecret: String?
    if provider.acceptsOAuthClientSecret,
      let raw = rawClientSecret?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty
    {
      guard let validated = CloudUploadTokenValidator.validate(raw) else {
        notice = CloudUploadError.invalidTokenFormat.description
        return
      }
      clientSecret = validated
    }

    connectGeneration &+= 1
    let activeGeneration = connectGeneration
    connectingProvider = provider
    notice = L10n.format("Finish signing in to %@ in your browser.", provider.title)
    connectTask = context.run { [weak self] in
      await self?.performConnect(
        provider: provider, clientID: clientID, providedSecret: clientSecret,
        activeGeneration: activeGeneration)
    }
  }

  public func cancelConnect() {
    guard connectingProvider != nil else { return }
    connectGeneration &+= 1
    connectTask?.cancel()
    connectTask = nil
    oauthFlow.cancelActive()
    connectingProvider = nil
    notice = L10n.string("Sign-in cancelled.")
  }

  /// Deletes the OAuth tokens (and the client secret) from the Keychain, then asks the provider to
  /// revoke them as a best effort. The manually pasted token, if any, is not touched.
  public func disconnect(_ provider: CloudProviderID) async {
    guard !isStopped, context.isActive else { return }
    if connectingProvider == provider { cancelConnect() }
    if isUploading { cancelUpload() }

    let expectedGeneration = generation
    let authorizer = self.authorizer
    // An unreadable token set must not make Disconnect impossible; it is deleted regardless.
    let tokens = try? await keychainAccess { try await authorizer.loadTokens(for: provider) }
    do {
      try await keychainAccess { try await authorizer.removeAll(for: provider) }
    } catch is CancellationError {
      return
    } catch PluginContextError.inactive {
      return
    } catch {
      guard !isStopped, context.isActive, generation == expectedGeneration else { return }
      notice = CloudUploadError.keychain.description
      return
    }
    guard !isStopped, context.isActive, generation == expectedGeneration else { return }
    configuration.oauthConnectedProviders.remove(provider)
    notice = L10n.format("Disconnected %@.", provider.title)

    if let tokens {
      let oauthClient = CloudOAuthClient(http: httpClient)
      context.run {
        await oauthClient.revoke(provider: provider, tokens: tokens)
      }
    }
  }

  private func performConnect(
    provider: CloudProviderID,
    clientID: String,
    providedSecret: String?,
    activeGeneration: UInt64
  ) async {
    defer {
      if !isStopped && connectGeneration == activeGeneration {
        connectingProvider = nil
        connectTask = nil
      }
    }
    do {
      let authorizer = self.authorizer
      var clientSecret = providedSecret
      if clientSecret == nil, provider.acceptsOAuthClientSecret {
        clientSecret = try await keychainAccess {
          try await authorizer.loadClientSecret(for: provider)
        }
      }
      guard isCurrentConnect(activeGeneration) else { return }

      let tokens = try await oauthFlow.connect(
        provider: provider, clientID: clientID, clientSecret: clientSecret, now: now)
      guard isCurrentConnect(activeGeneration) else { return }

      try await keychainAccess {
        try await authorizer.saveTokens(tokens, for: provider)
        if let providedSecret {
          try await authorizer.saveClientSecret(providedSecret, for: provider)
        }
      }
      guard isCurrentConnect(activeGeneration) else {
        // Cancelled or stopped while the Keychain was being written: leave no tokens behind that
        // the settings could not show or disconnect.
        if providedSecret != nil {
          try? await authorizer.removeAll(for: provider)
        } else {
          try? await authorizer.removeTokens(for: provider)
        }
        return
      }
      // The client ID is remembered only once it has produced working tokens, so a failed
      // Reconnect cannot break the refresh of the tokens that are still stored.
      configuration.oauthClientIDs[provider.rawValue] = clientID
      configuration.oauthConnectedProviders.insert(provider)
      notice = L10n.format("Connected to %@.", provider.title)
    } catch {
      guard isCurrentConnect(activeGeneration) else { return }
      if error is CancellationError { return }
      if let uploadError = error as? CloudUploadError {
        if uploadError == .cancelled { return }
        notice = uploadError.description
      } else {
        notice = CloudUploadError.network.description
      }
    }
  }

  private func isCurrentConnect(_ expectedGeneration: UInt64) -> Bool {
    !isStopped && context.isActive && connectGeneration == expectedGeneration
      && !Task.isCancelled
  }

  /// Runs `operation` under the plugin's Keychain permission gate.
  private func keychainAccess<T: Sendable>(
    _ operation: @escaping @Sendable () async throws -> T
  ) async throws -> T {
    var output: T?
    _ = try await context.requestAccess(to: .keychain) {
      output = try await operation()
      return true
    }
    guard let output else { throw CloudUploadError.keychain }
    return output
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

    // 1. Lazy Keychain read gated by context.requestAccess(to: .keychain). OAuth tokens that are
    // about to expire are refreshed here, before anything is sent.
    var credential: CloudUploadCredential
    do {
      let clientID = configuration.oauthClientID(for: provider)
      let isConnected = configuration.oauthConnectedProviders.contains(provider)
      let current = now()
      let resolved = try await keychainAccess { [authorizer] in
        try await authorizer.credential(
          for: provider, clientID: clientID, isOAuthConnected: isConnected, now: current)
      }
      guard isCurrent(activeGeneration) else { return }
      guard let resolved else {
        configuration.configuredProviders.remove(provider)
        configuration.oauthConnectedProviders.remove(provider)
        notice = CloudUploadError.notConfigured(provider).description
        return
      }
      credential = resolved
    } catch {
      await finishUploadFailure(error, provider: provider, activeGeneration: activeGeneration)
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

    // 3. Upload & validate share URL. A 401 on an OAuth token is answered with one refresh and
    // one retry; a manual token is never retried.
    var hasRetried = false
    while true {
      do {
        let result = try await service.upload(
          payload: payload,
          to: provider,
          token: credential.accessToken,
          now: now()
        )
        guard isCurrent(activeGeneration) else { return }
        lastResult = result
        notice = L10n.format("Uploaded %@ to %@.", result.fileName, provider.title)
        return
      } catch CloudUploadError.unauthorized(let rejected) where !hasRetried {
        guard case .oauth(let tokens) = credential, rejected == provider else {
          await finishUploadFailure(
            CloudUploadError.unauthorized(rejected), provider: provider,
            activeGeneration: activeGeneration)
          return
        }
        hasRetried = true
        do {
          let clientID = configuration.oauthClientID(for: provider)
          let current = now()
          let refreshed = try await keychainAccess { [authorizer] in
            try await authorizer.refresh(
              tokens, provider: provider, clientID: clientID, now: current)
          }
          guard isCurrent(activeGeneration) else { return }
          credential = .oauth(refreshed)
        } catch {
          await finishUploadFailure(error, provider: provider, activeGeneration: activeGeneration)
          return
        }
      } catch {
        await finishUploadFailure(error, provider: provider, activeGeneration: activeGeneration)
        return
      }
    }
  }

  /// Turns an error of the upload path into a notice. A refresh token that the provider no longer
  /// accepts also deletes the dead tokens, so the settings show "Connect" again.
  private func finishUploadFailure(
    _ error: any Error,
    provider: CloudProviderID,
    activeGeneration: UInt64
  ) async {
    if error is CancellationError { return }
    if let uploadError = error as? CloudUploadError, uploadError == .cancelled { return }
    if case PluginContextError.inactive = error { return }
    guard isCurrent(activeGeneration) else { return }
    guard let uploadError = error as? CloudUploadError else {
      notice = CloudUploadError.network.description
      return
    }
    notice = uploadError.description
    if case .oauthReconnectRequired = uploadError {
      configuration.oauthConnectedProviders.remove(provider)
      let authorizer = self.authorizer
      _ = try? await keychainAccess { try await authorizer.removeTokens(for: provider) }
    }
  }

  private func isCurrent(_ expectedGeneration: UInt64) -> Bool {
    !isStopped && context.isActive && generation == expectedGeneration && !Task.isCancelled
  }

  private func publishUploadingActivity(fileName: String, provider: CloudProviderID) {
    context.publish(
      LiveActivity(
        key: Self.activityKey,
        title: L10n.format("Uploading to %@", provider.title),
        systemImage: "icloud.and.arrow.up",
        content: .text(fileName),
        priority: .standard,
        action: LiveActivity.Action(title: L10n.string("Cancel"), commandKey: "cloud-upload.cancel")
      )
    )
  }

  private func refreshCommands() {
    var commands: [PluginCommand] = []
    if isUploading {
      commands.append(
        PluginCommand(
          key: "cloud-upload.cancel",
          title: L10n.string("Cancel Cloud Upload"),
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
