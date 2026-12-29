import Foundation
import NotchCore
import NotchPluginSDK
import NotchTestSupport
import PluginKeychain
import Testing

@testable import PluginCloudUpload

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

@MainActor
private final class CloudOAuthModelHarness {
  static let now = Date(timeIntervalSince1970: 2_000_000)
  static let payload = CloudUploadFilePayload(
    fileName: "report.pdf", fileExtension: "pdf", mimeType: "application/pdf",
    data: Data("hello cloud".utf8))
  static let driveOK = CloudUploadStubHTTPClient.Answer(
    body: Data(#"{"id":"1Ab","webViewLink":"https://drive.google.com/file/d/1Ab/view"}"#.utf8))

  let host = CloudUploadFakeHost()
  let context: PluginContext
  let keychain: CloudUploadFakeKeychain
  let http: CloudUploadStubHTTPClient
  let listener = CloudOAuthFakeListener()
  let browser = CloudOAuthFakeBrowser()
  let model: CloudUploadModel

  init(
    answers: [CloudUploadStubHTTPClient.Answer] = [],
    keychain items: [KeychainItem: String] = [:]
  ) {
    context = PluginContext(
      manifest: CloudUploadPlugin.manifest, host: host, store: InMemoryStore())
    keychain = CloudUploadFakeKeychain(items)
    http = CloudUploadStubHTTPClient(answers: answers)
    model = CloudUploadModel(
      context: context, keychain: keychain, httpClient: http,
      fileReader: CloudUploadFakeFileReader(result: .success(Self.payload)),
      redirectListener: listener, browser: browser, random: CloudOAuthFakeRandom(),
      sleep: CloudOAuthTestSleep.never, now: { Self.now })
  }

  static func tokenJSON(
    access: String = "ya29.STORED", refresh: String? = "1//STORED-REFRESH",
    expiresIn: TimeInterval = 3600
  ) -> String {
    let set = CloudOAuthTokenSet(
      accessToken: access, refreshToken: refresh, expiresAt: now.addingTimeInterval(expiresIn))
    return String(decoding: (try? JSONEncoder().encode(set)) ?? Data(), as: UTF8.self)
  }

  /// A model that is already connected through OAuth, with the tokens in the fake Keychain.
  static func connected(
    provider: CloudProviderID = .googleDrive,
    tokenJSON: String = CloudOAuthModelHarness.tokenJSON(),
    clientID: String? = "my-client",
    answers: [CloudUploadStubHTTPClient.Answer] = [],
    extra: [KeychainItem: String] = [:]
  ) -> CloudOAuthModelHarness {
    var items = extra
    items[provider.oauthTokenSetItem] = tokenJSON
    let harness = CloudOAuthModelHarness(answers: answers, keychain: items)
    harness.model.configuration.selectedProvider = provider
    harness.model.configuration.oauthConnectedProviders.insert(provider)
    if let clientID { harness.model.configuration.oauthClientIDs[provider.rawValue] = clientID }
    return harness
  }

  func finishConnect() async {
    await model.connectTask?.value
  }

  func upload() async {
    model.startUpload(of: URL(fileURLWithPath: "/tmp/report.pdf"))
    await waitUntil { !self.model.isUploading }
  }

  func waitUntil(_ condition: @MainActor () -> Bool) async {
    var remaining = 200_000
    while !condition() && remaining > 0 {
      remaining -= 1
      await Task.yield()
    }
    if !condition() { Issue.record("condition never became true") }
  }

  func storedTokens(_ provider: CloudProviderID = .googleDrive) async -> CloudOAuthTokenSet? {
    guard let json = await keychain.secrets[provider.oauthTokenSetItem] else { return nil }
    return try? JSONDecoder().decode(CloudOAuthTokenSet.self, from: Data(json.utf8))
  }

  func signIn(code: String? = "AUTH", error: String? = nil) {
    let listener = self.listener
    let browser = self.browser
    browser.onOpen = { _ in
      listener.sessions.last?.deliver(browser.redirect(code: code, error: error))
    }
  }
}

@Suite("PluginCloudUpload OAuth: model")
@MainActor
struct CloudOAuthModelTests {
  // MARK: Nothing happens until the user acts

  @Test("start() and an unconfigured upload never open a listener, browser, Keychain or network")
  func nothingAtRest() async {
    let harness = CloudOAuthModelHarness()
    #expect(harness.listener.openCount == 0)
    #expect(harness.browser.opened.isEmpty)
    #expect(harness.http.requests.isEmpty)
    #expect(await harness.keychain.readCount == 0)
    harness.model.handleDroppedFiles([URL(fileURLWithPath: "/tmp/report.pdf")])
    #expect(harness.listener.openCount == 0)
    #expect(harness.http.requests.isEmpty)
    harness.model.stop()
  }

  // MARK: Connect

  @Test("Connect (Google): tokens and the user's own client secret land only in the Keychain")
  func connectGoogle() async throws {
    let harness = CloudOAuthModelHarness(answers: [.init(body: CloudOAuthTestJSON.token())])
    harness.signIn()
    harness.model.connect(.googleDrive, clientID: " my-client ", clientSecret: " GOCSPX-secret ")
    #expect(harness.model.connectingProvider == .googleDrive)
    await harness.finishConnect()

    #expect(harness.model.connectingProvider == nil)
    #expect(harness.model.configuration.oauthConnectedProviders == [.googleDrive])
    #expect(harness.model.configuration.oauthClientID(for: .googleDrive) == "my-client")
    #expect(harness.model.notice == "Connected to Google Drive.")
    let stored = try #require(await harness.storedTokens())
    #expect(stored.accessToken == "ya29.NEW_ACCESS")
    #expect(stored.refreshToken == "1//REFRESH")
    #expect(stored.expiresAt == CloudOAuthModelHarness.now.addingTimeInterval(3599))
    #expect(
      await harness.keychain.secrets[CloudProviderID.googleDrive.oauthClientSecretItem]
        == "GOCSPX-secret")
    // The manual path is untouched and nothing is migrated.
    #expect(await harness.keychain.secrets[CloudProviderID.googleDrive.keychainItem] == nil)
    #expect(harness.model.configuration.configuredProviders.isEmpty)
    // Secrets never reach the preferences the host persists.
    let preferences = String(
      decoding: try JSONEncoder().encode(harness.model.configuration), as: UTF8.self)
    #expect(!preferences.contains("ya29"))
    #expect(!preferences.contains("GOCSPX"))
    #expect(!preferences.contains("REFRESH"))
    let exchange = CloudOAuthTestJSON.formFields(try #require(harness.http.bodies.first))
    #expect(exchange["client_secret"] == "GOCSPX-secret")
    #expect(harness.http.requests.count == 1)
  }

  @Test("Connect (Dropbox) ignores a client secret and uses the Dropbox endpoints")
  func connectDropbox() async throws {
    let harness = CloudOAuthModelHarness(answers: [.init(body: CloudOAuthTestJSON.token())])
    harness.signIn()
    harness.model.connect(.dropbox, clientID: "dbx-key", clientSecret: "ignored")
    await harness.finishConnect()
    #expect(harness.model.configuration.oauthConnectedProviders == [.dropbox])
    #expect(harness.browser.opened.first?.host == "www.dropbox.com")
    #expect(harness.http.requests.first?.url?.host == "api.dropboxapi.com")
    #expect(await harness.keychain.secrets[CloudProviderID.dropbox.oauthClientSecretItem] == nil)
    #expect(
      CloudOAuthTestJSON.formFields(try #require(harness.http.bodies.first))["client_secret"] == nil
    )
  }

  @Test("Connect without a valid client ID opens nothing")
  func connectNeedsClientID() async {
    let harness = CloudOAuthModelHarness()
    harness.model.connect(.googleDrive, clientID: "   ")
    #expect(harness.model.notice == CloudUploadError.oauthClientIDMissing(.googleDrive).description)
    harness.model.connect(.googleDrive, clientID: "has space")
    #expect(harness.model.notice == CloudUploadError.oauthInvalidClientID.description)
    harness.model.connect(.googleDrive, clientID: "ok", clientSecret: "bad secret")
    #expect(harness.model.notice == CloudUploadError.invalidTokenFormat.description)
    #expect(harness.model.connectingProvider == nil)
    #expect(harness.listener.openCount == 0)
    #expect(harness.browser.opened.isEmpty)
    #expect(harness.http.requests.isEmpty)
  }

  @Test("A refused or failed sign-in stores nothing and says why")
  func connectFailureStoresNothing() async {
    let denied = CloudOAuthModelHarness()
    denied.signIn(code: nil, error: "access_denied")
    denied.model.connect(.dropbox, clientID: "key")
    await denied.finishConnect()
    #expect(denied.model.notice == CloudUploadError.oauthDenied.description)
    #expect(denied.model.configuration.oauthConnectedProviders.isEmpty)
    #expect(await denied.keychain.secrets.isEmpty)
    #expect(await denied.keychain.writeCount == 0)

    let rejected = CloudOAuthModelHarness(answers: [
      .init(status: 400, body: CloudOAuthTestJSON.error("invalid_client", description: "tok-123"))
    ])
    rejected.signIn()
    rejected.model.connect(.googleDrive, clientID: "key", clientSecret: "typed-secret")
    await rejected.finishConnect()
    #expect(rejected.model.notice == CloudOAuthErrorCode.invalidClient.description)
    #expect(rejected.model.notice?.contains("tok-123") == false)
    #expect(await rejected.keychain.secrets.isEmpty)
    #expect(rejected.model.connectingProvider == nil)
  }

  @Test("A failed Reconnect keeps the client ID that the stored tokens belong to")
  func failedReconnectKeepsClientID() async throws {
    let harness = CloudOAuthModelHarness.connected(clientID: "old-client")
    harness.signIn(code: nil, error: "access_denied")
    harness.model.connect(.googleDrive, clientID: "new-client")
    await harness.finishConnect()
    #expect(harness.model.configuration.oauthClientID(for: .googleDrive) == "old-client")
    #expect(harness.model.configuration.oauthConnectedProviders == [.googleDrive])
    #expect(await harness.storedTokens() != nil)
  }

  @Test("Credentials print redacted")
  func credentialDescriptionIsRedacted() {
    #expect(!"\(CloudUploadCredential.manual("ya29.MANUAL"))".contains("MANUAL"))
    #expect(!String(reflecting: CloudUploadCredential.manual("ya29.MANUAL")).contains("MANUAL"))
  }

  @Test("cancelConnect and stop() close the listener at once and leave nothing behind")
  func connectTeardown() async throws {
    let cancelled = CloudOAuthModelHarness()
    cancelled.model.connect(.googleDrive, clientID: "key")
    await cancelled.waitUntil { !cancelled.browser.opened.isEmpty }
    let session = try #require(cancelled.listener.sessions.first)
    cancelled.model.cancelConnect()
    #expect(session.closeCount >= 1)
    #expect(cancelled.model.connectingProvider == nil)
    await cancelled.finishConnect()
    #expect(cancelled.http.requests.isEmpty)
    #expect(await cancelled.keychain.secrets.isEmpty)

    let stopped = CloudOAuthModelHarness(answers: [.init(body: CloudOAuthTestJSON.token())])
    stopped.model.connect(.googleDrive, clientID: "key")
    await stopped.waitUntil { !stopped.browser.opened.isEmpty }
    let second = try #require(stopped.listener.sessions.first)
    let task = stopped.model.connectTask
    stopped.model.stop()
    #expect(second.closeCount >= 1)
    #expect(stopped.model.connectingProvider == nil)
    // A redirect that arrives after stop() is dropped.
    second.deliver(stopped.browser.redirect(code: "LATE"))
    await task?.value
    #expect(stopped.http.requests.isEmpty)
    #expect(await stopped.keychain.secrets.isEmpty)
    #expect(stopped.model.configuration.oauthConnectedProviders.isEmpty)
  }

  @Test("Connect and upload exclude each other")
  func connectAndUploadExclude() async throws {
    let harness = CloudOAuthModelHarness.connected(answers: [
      .init(body: CloudOAuthModelHarness.driveOK.body, delayNanoseconds: 200_000_000)
    ])
    harness.model.startUpload(of: URL(fileURLWithPath: "/tmp/report.pdf"))
    harness.model.connect(.dropbox, clientID: "key")
    #expect(harness.model.notice == CloudUploadError.oauthBusy.description)
    #expect(harness.model.connectingProvider == nil)
    harness.model.cancelUpload()

    let connecting = CloudOAuthModelHarness.connected()
    connecting.model.connect(.dropbox, clientID: "key")
    connecting.model.startUpload(of: URL(fileURLWithPath: "/tmp/report.pdf"))
    #expect(!connecting.model.isUploading)
    #expect(connecting.model.notice == CloudUploadError.oauthBusy.description)
    connecting.model.stop()
  }

  // MARK: Upload with OAuth tokens

  @Test("A fresh OAuth token is sent as the Bearer token with no refresh request")
  func uploadUsesStoredToken() async throws {
    let harness = CloudOAuthModelHarness.connected(answers: [CloudOAuthModelHarness.driveOK])
    await harness.upload()
    #expect(harness.http.requests.count == 1)
    #expect(
      harness.http.requests.first?.value(forHTTPHeaderField: "Authorization")
        == "Bearer ya29.STORED")
    #expect(harness.model.lastResult?.shareURL.host == "drive.google.com")
  }

  @Test("A token that expires within two minutes is refreshed before the upload and saved")
  func refreshBeforeExpiry() async throws {
    let harness = CloudOAuthModelHarness.connected(
      tokenJSON: CloudOAuthModelHarness.tokenJSON(expiresIn: 60),
      answers: [
        .init(body: CloudOAuthTestJSON.token(access: "ya29.REFRESHED", refresh: nil)),
        CloudOAuthModelHarness.driveOK,
      ])
    await harness.upload()

    #expect(harness.http.requests.count == 2)
    #expect(harness.http.requests[0].url?.absoluteString == "https://oauth2.googleapis.com/token")
    let fields = CloudOAuthTestJSON.formFields(harness.http.bodies[0])
    #expect(fields["grant_type"] == "refresh_token")
    #expect(fields["refresh_token"] == "1//STORED-REFRESH")
    #expect(fields["client_id"] == "my-client")
    #expect(
      harness.http.requests[1].value(forHTTPHeaderField: "Authorization")
        == "Bearer ya29.REFRESHED")
    let stored = try #require(await harness.storedTokens())
    #expect(stored.accessToken == "ya29.REFRESHED")
    #expect(stored.refreshToken == "1//STORED-REFRESH")
    #expect(stored.expiresAt == CloudOAuthModelHarness.now.addingTimeInterval(3599))
    #expect(harness.model.lastResult != nil)
  }

  @Test("A refresh sends the user's stored Google client secret")
  func refreshSendsStoredSecret() async throws {
    let harness = CloudOAuthModelHarness.connected(
      tokenJSON: CloudOAuthModelHarness.tokenJSON(expiresIn: 10),
      answers: [.init(body: CloudOAuthTestJSON.token()), CloudOAuthModelHarness.driveOK],
      extra: [CloudProviderID.googleDrive.oauthClientSecretItem: "GOCSPX-stored"])
    await harness.upload()
    #expect(
      CloudOAuthTestJSON.formFields(harness.http.bodies[0])["client_secret"] == "GOCSPX-stored")
  }

  @Test("A 401 triggers exactly one refresh and one retry")
  func unauthorizedRetriesOnce() async throws {
    let harness = CloudOAuthModelHarness.connected(answers: [
      .init(status: 401, body: Data(#"{"error":{"message":"expired"}}"#.utf8)),
      .init(body: CloudOAuthTestJSON.token(access: "ya29.AFTER401", refresh: nil)),
      CloudOAuthModelHarness.driveOK,
    ])
    await harness.upload()
    #expect(harness.http.requests.count == 3)
    #expect(harness.http.requests[1].url?.host == "oauth2.googleapis.com")
    #expect(
      harness.http.requests[2].value(forHTTPHeaderField: "Authorization") == "Bearer ya29.AFTER401")
    #expect(harness.model.lastResult != nil)
    #expect((await harness.storedTokens())?.accessToken == "ya29.AFTER401")
  }

  @Test("A second 401 after the retry stops: no refresh loop")
  func unauthorizedTwiceStops() async throws {
    let harness = CloudOAuthModelHarness.connected(answers: [
      .init(status: 401, body: Data()),
      .init(body: CloudOAuthTestJSON.token(access: "ya29.STILL-BAD", refresh: nil)),
      .init(status: 401, body: Data()),
    ])
    await harness.upload()
    #expect(harness.http.requests.count == 3)
    #expect(harness.model.lastResult == nil)
    #expect(harness.model.notice == CloudUploadError.unauthorized(.googleDrive).description)
  }

  @Test("A 401 on a manually pasted token is not retried and never touches OAuth endpoints")
  func manualTokenNotRetried() async throws {
    let harness = CloudOAuthModelHarness(
      answers: [.init(status: 401, body: Data())],
      keychain: [CloudProviderID.googleDrive.keychainItem: "ya29.MANUAL"])
    harness.model.configuration.configuredProviders.insert(.googleDrive)
    await harness.upload()
    #expect(harness.http.requests.count == 1)
    #expect(
      harness.http.requests.first?.value(forHTTPHeaderField: "Authorization")
        == "Bearer ya29.MANUAL")
    #expect(harness.model.notice == CloudUploadError.unauthorized(.googleDrive).description)
    // Only the manual item was read: no OAuth token-set lookup for a user who never connected.
    #expect(await harness.keychain.readCount == 1)
  }

  @Test("The manual token path still uploads and OAuth tokens win when both exist")
  func manualAndOAuthCoexist() async throws {
    let manualOnly = CloudOAuthModelHarness(
      answers: [CloudOAuthModelHarness.driveOK],
      keychain: [CloudProviderID.googleDrive.keychainItem: "ya29.MANUAL"])
    manualOnly.model.configuration.configuredProviders.insert(.googleDrive)
    await manualOnly.upload()
    #expect(manualOnly.model.lastResult != nil)
    #expect(manualOnly.http.requests.count == 1)

    let both = CloudOAuthModelHarness.connected(
      answers: [CloudOAuthModelHarness.driveOK],
      extra: [CloudProviderID.googleDrive.keychainItem: "ya29.MANUAL"])
    both.model.configuration.configuredProviders.insert(.googleDrive)
    await both.upload()
    #expect(
      both.http.requests.first?.value(forHTTPHeaderField: "Authorization") == "Bearer ya29.STORED")
  }

  @Test("A dead refresh token deletes the tokens and asks for a new sign-in; nothing is uploaded")
  func deadGrantDisconnects() async throws {
    let harness = CloudOAuthModelHarness.connected(
      tokenJSON: CloudOAuthModelHarness.tokenJSON(expiresIn: 5),
      answers: [.init(status: 400, body: CloudOAuthTestJSON.error("invalid_grant"))])
    await harness.upload()
    #expect(harness.http.requests.count == 1)
    #expect(
      harness.model.notice == CloudUploadError.oauthReconnectRequired(.googleDrive).description)
    #expect(harness.model.configuration.oauthConnectedProviders.isEmpty)
    #expect(await harness.storedTokens() == nil)
    #expect(harness.model.lastResult == nil)
  }

  @Test("Expired tokens without a refresh token need a new sign-in; no network call")
  func expiredWithoutRefreshToken() async throws {
    let harness = CloudOAuthModelHarness.connected(
      tokenJSON: CloudOAuthModelHarness.tokenJSON(refresh: nil, expiresIn: -10))
    await harness.upload()
    #expect(harness.http.requests.isEmpty)
    #expect(
      harness.model.notice == CloudUploadError.oauthReconnectRequired(.googleDrive).description)
  }

  @Test("A refresh needs the client ID; without it nothing is sent")
  func refreshNeedsClientID() async throws {
    let harness = CloudOAuthModelHarness.connected(
      tokenJSON: CloudOAuthModelHarness.tokenJSON(expiresIn: 5), clientID: nil)
    await harness.upload()
    #expect(harness.http.requests.isEmpty)
    #expect(harness.model.notice == CloudUploadError.oauthClientIDMissing(.googleDrive).description)
    // The tokens stay: only a missing setting stopped this attempt.
    #expect(await harness.storedTokens() != nil)
  }

  @Test("An unreadable stored token set is an error, never silently replaced")
  func corruptTokenSet() async throws {
    let harness = CloudOAuthModelHarness.connected(tokenJSON: "{not json")
    await harness.upload()
    #expect(harness.http.requests.isEmpty)
    #expect(harness.model.notice == CloudUploadError.keychain.description)
    #expect(
      await harness.keychain.secrets[CloudProviderID.googleDrive.oauthTokenSetItem] == "{not json")
  }

  // MARK: Disconnect

  @Test("Disconnect deletes the tokens and the client secret, keeps the manual token and revokes")
  func disconnectDeletesAndRevokes() async throws {
    let harness = CloudOAuthModelHarness.connected(
      answers: [.init(status: 200, body: Data())],
      extra: [
        CloudProviderID.googleDrive.oauthClientSecretItem: "GOCSPX-stored",
        CloudProviderID.googleDrive.keychainItem: "ya29.MANUAL",
      ])
    harness.model.configuration.configuredProviders.insert(.googleDrive)
    await harness.model.disconnect(.googleDrive)

    #expect(await harness.storedTokens() == nil)
    #expect(
      await harness.keychain.secrets[CloudProviderID.googleDrive.oauthClientSecretItem] == nil)
    #expect(
      await harness.keychain.secrets[CloudProviderID.googleDrive.keychainItem] == "ya29.MANUAL")
    #expect(harness.model.configuration.oauthConnectedProviders.isEmpty)
    #expect(harness.model.configuration.configuredProviders == [.googleDrive])
    #expect(harness.model.notice == "Disconnected Google Drive.")

    await harness.waitUntil { !harness.http.requests.isEmpty }
    let revoke = try #require(harness.http.requests.first)
    #expect(revoke.url?.absoluteString == "https://oauth2.googleapis.com/revoke")
    #expect(CloudOAuthTestJSON.formFields(harness.http.bodies[0])["token"] == "1//STORED-REFRESH")
  }

  @Test("Disconnect still deletes everything when revoking fails or the item is unreadable")
  func disconnectIsRobust() async throws {
    let failing = CloudOAuthModelHarness.connected(
      provider: .dropbox, answers: [.init(status: 500, body: Data("boom".utf8))])
    await failing.model.disconnect(.dropbox)
    #expect(await failing.storedTokens(.dropbox) == nil)
    #expect(failing.model.configuration.oauthConnectedProviders.isEmpty)
    await failing.waitUntil { !failing.http.requests.isEmpty }
    #expect(
      failing.http.requests.first?.value(forHTTPHeaderField: "Authorization")
        == "Bearer ya29.STORED")

    let corrupt = CloudOAuthModelHarness.connected(tokenJSON: "garbage")
    await corrupt.model.disconnect(.googleDrive)
    #expect(await corrupt.keychain.secrets[CloudProviderID.googleDrive.oauthTokenSetItem] == nil)
    #expect(corrupt.model.configuration.oauthConnectedProviders.isEmpty)
    #expect(corrupt.http.requests.isEmpty)
  }

  @Test("Disconnect during an upload cancels it so a refresh cannot bring the tokens back")
  func disconnectCancelsUpload() async throws {
    let harness = CloudOAuthModelHarness.connected(answers: [
      .init(body: CloudOAuthModelHarness.driveOK.body, delayNanoseconds: 200_000_000)
    ])
    harness.model.startUpload(of: URL(fileURLWithPath: "/tmp/report.pdf"))
    #expect(harness.model.isUploading)
    await harness.model.disconnect(.googleDrive)
    #expect(!harness.model.isUploading)
    #expect(await harness.storedTokens() == nil)
    #expect(harness.model.lastResult == nil)
  }

  // MARK: Hygiene

  @Test("No notice or error text ever contains a token, code or client secret")
  func noSecretsInMessages() async throws {
    let harness = CloudOAuthModelHarness.connected(
      tokenJSON: CloudOAuthModelHarness.tokenJSON(access: "ya29.TOPSECRET", expiresIn: 5),
      answers: [
        .init(
          status: 500, body: Data(#"{"error":"1//STORED-REFRESH ya29.TOPSECRET"}"#.utf8))
      ])
    await harness.upload()
    let notice = harness.model.notice ?? ""
    #expect(!notice.contains("TOPSECRET"))
    #expect(!notice.contains("STORED-REFRESH"))
    for error in [
      CloudUploadError.oauthRejected(.invalidGrant), .oauthTimedOut, .oauthDenied,
      .oauthCallbackInvalid, .oauthReconnectRequired(.dropbox),
    ] {
      #expect(!error.description.contains("ya29"))
    }
  }
}
