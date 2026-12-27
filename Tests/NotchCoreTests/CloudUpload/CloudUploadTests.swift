import Foundation
import NotchCore
import NotchPluginSDK
import PluginKeychain
import Synchronization
import Testing

@testable import PluginCloudUpload

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

@MainActor
final class CloudUploadFakeHost: PluginHost {
  var activities: [String: LiveActivity] = [:]
  var commands: [PluginCommand] = []

  func publish(_ activity: LiveActivity, from plugin: PluginID) {
    activities[activity.key] = activity
  }

  func endActivity(key: String, from plugin: PluginID) {
    activities.removeValue(forKey: key)
  }

  func setCommands(_ commands: [PluginCommand], from plugin: PluginID) {
    self.commands = commands
  }
}

actor CloudUploadFakeKeychain: KeychainStore {
  private(set) var secrets: [KeychainItem: String] = [:]
  private(set) var readCount = 0
  private(set) var writeCount = 0

  init(_ initial: [KeychainItem: String] = [:]) {
    self.secrets = initial
  }

  func secret(for item: KeychainItem) -> String? {
    readCount += 1
    return secrets[item]
  }

  func setSecret(_ secret: String, for item: KeychainItem) {
    writeCount += 1
    secrets[item] = secret
  }

  func removeSecret(for item: KeychainItem) {
    secrets[item] = nil
  }
}

final class CloudUploadStubHTTPClient: CloudUploadHTTPClient, Sendable {
  struct Answer: Sendable {
    var status = 200
    var url: URL?
    var body: Data
    var delayNanoseconds: UInt64 = 0
  }

  private struct State: Sendable {
    var requests: [URLRequest] = []
    var bodies: [Data] = []
    var cancelCount = 0
    var queue: [Answer]
  }

  private let state: Mutex<State>

  init(answers: [Answer] = []) {
    self.state = Mutex(State(queue: answers))
  }

  var requests: [URLRequest] { state.withLock { $0.requests } }
  var bodies: [Data] { state.withLock { $0.bodies } }
  var cancelCount: Int { state.withLock { $0.cancelCount } }

  func send(
    _ request: URLRequest,
    body: Data,
    maxResponseBytes: Int
  ) async throws -> (Data, HTTPURLResponse) {
    let answer = state.withLock { s -> Answer in
      s.requests.append(request)
      s.bodies.append(body)
      return s.queue.isEmpty ? Answer(body: Data("{}".utf8)) : s.queue.removeFirst()
    }
    if answer.delayNanoseconds > 0 {
      try await Task.sleep(nanoseconds: answer.delayNanoseconds)
    }
    if answer.body.count > maxResponseBytes {
      throw CloudUploadError.responseTooLarge
    }
    let responseURL = try #require(answer.url ?? request.url)
    let response = try #require(
      HTTPURLResponse(
        url: responseURL,
        statusCode: answer.status,
        httpVersion: nil,
        headerFields: nil
      )
    )
    return (answer.body, response)
  }

  func cancelAll() {
    state.withLock { $0.cancelCount += 1 }
  }
}

struct CloudUploadFakeFileReader: CloudUploadFileReading {
  var result: Result<CloudUploadFilePayload, CloudUploadError>

  func readRegularFile(at url: URL, maxBytes: Int) async throws -> CloudUploadFilePayload {
    try result.get()
  }
}

@Suite("PluginCloudUpload")
struct CloudUploadTests {
  private static let samplePayload = CloudUploadFilePayload(
    fileName: "report.pdf",
    fileExtension: "pdf",
    mimeType: "application/pdf",
    data: Data("hello cloud".utf8)
  )

  @Test("FileDropOffer is strictly narrow (never .anything, max 1 file)")
  @MainActor
  func narrowFileDropOffer() {
    let plugin = CloudUploadPlugin(
      keychain: CloudUploadFakeKeychain(),
      httpClient: CloudUploadStubHTTPClient(),
      fileReader: CloudUploadFakeFileReader(result: .success(Self.samplePayload))
    )
    let offer = plugin.fileDropOffer
    #expect(offer.title == "Cloud Upload")
    #expect(offer.maximumFileCount == 1)
    #expect(offer.requiresChooser)
    #expect(offer.accepted != .anything)
    #expect(offer.accepts([URL(fileURLWithPath: "/tmp/a.pdf")]))
    #expect(offer.accepts([URL(fileURLWithPath: "/tmp/photo.PNG")]))
    #expect(
      !offer.accepts([URL(fileURLWithPath: "/tmp/a.pdf"), URL(fileURLWithPath: "/tmp/b.pdf")]))
    #expect(!offer.accepts([URL(fileURLWithPath: "/tmp/app.sh")]))
    #expect(!offer.accepts([URL(fileURLWithPath: "/tmp/folder.pdf", isDirectory: true)]))
  }

  @Test("start() never touches Keychain or network; unconfigured upload shows config notice")
  @MainActor
  func zeroStartTrafficAndUnconfiguredPrompt() async {
    let host = CloudUploadFakeHost()
    let context = PluginContext(
      manifest: CloudUploadPlugin.manifest, host: host, store: InMemoryStore())
    let keychain = CloudUploadFakeKeychain()
    let http = CloudUploadStubHTTPClient()
    let plugin = CloudUploadPlugin(
      keychain: keychain,
      httpClient: http,
      fileReader: CloudUploadFakeFileReader(result: .success(Self.samplePayload))
    )

    plugin.start(context: context)
    #expect(await keychain.readCount == 0)
    #expect(http.requests.isEmpty)
    #expect(host.activities.isEmpty)

    plugin.receiveDroppedFiles([URL(fileURLWithPath: "/tmp/report.pdf")])
    #expect(await keychain.readCount == 0)
    #expect(http.requests.isEmpty)
    #expect(plugin.model?.notice?.contains("Settings") == true)
    plugin.stop()
  }

  @Test("Pinned hosts reject HTTP, trailing dots, non-443 ports, credentials, and foreign hosts")
  func pinnedHostAndShareURLValidation() {
    let hosts = CloudUploadConstants.allAllowedAPIHosts
    #expect(
      CloudUploadHTTPSecurity.isAllowedURL(
        URL(string: "https://www.googleapis.com/upload/drive/v3/files"), allowedHosts: hosts))
    #expect(
      !CloudUploadHTTPSecurity.isAllowedURL(
        URL(string: "http://www.googleapis.com/upload/drive/v3/files"), allowedHosts: hosts))
    #expect(
      !CloudUploadHTTPSecurity.isAllowedURL(
        URL(string: "https://www.googleapis.com./upload/drive/v3/files"), allowedHosts: hosts))
    #expect(
      !CloudUploadHTTPSecurity.isAllowedURL(
        URL(string: "https://www.googleapis.com:8443/upload/drive/v3/files"), allowedHosts: hosts))
    #expect(
      !CloudUploadHTTPSecurity.isAllowedURL(
        URL(string: "https://user:pass@www.googleapis.com/upload/drive/v3/files"),
        allowedHosts: hosts))
    #expect(
      !CloudUploadHTTPSecurity.isAllowedURL(
        URL(string: "https://evil.example.com/upload"), allowedHosts: hosts))

    // Share URLs.
    #expect(
      CloudUploadShareURLValidator.validate(
        "https://drive.google.com/file/d/abc123/view", for: .googleDrive) != nil)
    #expect(
      CloudUploadShareURLValidator.validate(
        "https://evil.example.com/file/d/abc123/view", for: .googleDrive) == nil)
    #expect(
      CloudUploadShareURLValidator.validate(
        "https://www.dropbox.com/s/xyz/report.pdf?dl=0", for: .dropbox) != nil)
    #expect(
      CloudUploadShareURLValidator.validate(
        "http://www.dropbox.com/s/xyz/report.pdf?dl=0", for: .dropbox) == nil)
    #expect(
      CloudUploadShareURLValidator.validate(
        "https://user@www.dropbox.com/s/xyz/report.pdf", for: .dropbox) == nil)
    #expect(CloudUploadShareURLValidator.googleDriveFallbackURL(fileID: "abc_123-XYZ") != nil)
    #expect(CloudUploadShareURLValidator.googleDriveFallbackURL(fileID: "../evil") == nil)
  }

  @Test("Token validation rejects CRLF/whitespace/non-ASCII; error messages redact tokens")
  func tokenValidationAndRedaction() {
    #expect(CloudUploadTokenValidator.validate("ya29.valid_token-123") == "ya29.valid_token-123")
    #expect(CloudUploadTokenValidator.validate("") == nil)
    #expect(CloudUploadTokenValidator.validate("token with space") == nil)
    #expect(CloudUploadTokenValidator.validate("tok\r\nX-Injected: 1") == nil)
    #expect(CloudUploadTokenValidator.validate("łódź") == nil)

    let secret = "ya29.SUPER_SECRET_TOKEN"
    // Split token with zero-width space; sanitizer runs BEFORE redaction so it is caught!
    let json = Data(
      #"{"error":{"message":"Bad key ya29.\#(UnicodeScalar(0x200B)!)SUPER_SECRET_TOKEN in Bearer otherSecret"}}"#
        .utf8
    )
    let redacted = CloudUploadHTTPSecurity.sanitizedServerMessage(from: json, secret: secret)
    #expect(!redacted.contains("SUPER_SECRET_TOKEN"))
    #expect(!redacted.contains("otherSecret"))
    #expect(redacted.contains("•••"))
  }

  @Test("Dropbox-API-Arg escapes Polish/emoji to ASCII \\uXXXX and rejects path traversal")
  func dropboxHeaderEncoding() throws {
    let encoded = CloudUploadHeaderEncoder.escapeNonASCIIForHTTPHeader(#"{"path":"/zażółć😀.pdf"}"#)
    #expect(encoded.utf8.allSatisfy { $0 <= 0x7F })
    #expect(encoded.contains("\\u017c"))
    #expect(encoded.contains("\\ud83d\\ude00"))

    #expect(throws: CloudUploadError.invalidFileName) {
      try CloudUploadHeaderEncoder.sanitizedFileName("../secret.pdf")
    }
    #expect(throws: CloudUploadError.invalidFileName) {
      try CloudUploadHeaderEncoder.sanitizedFileName("dir/file.pdf")
    }
    #expect(try CloudUploadHeaderEncoder.sanitizedFileName("a\r\nb\"c.pdf") == "abc.pdf")
  }

  @Test("Google Drive upload sends Bearer header only, refuses redirect, and handles 256 KiB cap")
  func googleDriveUploadAndLimits() async throws {
    let secret = "ya29.DRIVE_TOKEN"
    let http = CloudUploadStubHTTPClient(answers: [
      .init(
        status: 200,
        body: Data(
          #"{"id":"1AbCd_ef","webViewLink":"https://drive.google.com/file/d/1AbCd_ef/view"}"#.utf8)
      )
    ])
    let service = CloudUploadService(client: http)
    let result = try await service.upload(
      payload: Self.samplePayload,
      to: .googleDrive,
      token: secret,
      now: Date(timeIntervalSince1970: 100)
    )
    #expect(result.shareURL.absoluteString == "https://drive.google.com/file/d/1AbCd_ef/view")
    let request = try #require(http.requests.first)
    #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(secret)")
    #expect(request.url?.absoluteString.contains(secret) == false)

    // 3xx redirect rejected explicitly.
    let redirectHTTP = CloudUploadStubHTTPClient(answers: [.init(status: 302, body: Data())])
    await #expect(throws: CloudUploadError.blockedRequest) {
      _ = try await CloudUploadService(client: redirectHTTP).upload(
        payload: Self.samplePayload, to: .googleDrive, token: secret, now: Date())
    }

    // 256 KiB + 1 response body rejected explicitly.
    let oversizedHTTP = CloudUploadStubHTTPClient(answers: [
      .init(
        status: 200, body: Data(repeating: 0x41, count: CloudUploadConstants.maxResponseBytes + 1))
    ])
    await #expect(throws: CloudUploadError.responseTooLarge) {
      _ = try await CloudUploadService(client: oversizedHTTP).upload(
        payload: Self.samplePayload, to: .googleDrive, token: secret, now: Date())
    }
  }

  @Test("Dropbox upload falls back to list_shared_links when 409 omits metadata.url")
  func dropboxExistingLinkFallback() async throws {
    let http = CloudUploadStubHTTPClient(answers: [
      .init(status: 200, body: Data(#"{"path_display":"/report.pdf"}"#.utf8)),
      .init(status: 409, body: Data(#"{"error":{".tag":"shared_link_already_exists"}}"#.utf8)),
      .init(
        status: 200,
        body: Data(
          #"{"links":[{"url":"https://www.dropbox.com/s/existing/report.pdf?dl=0"}]}"#.utf8)
      ),
    ])
    let result = try await CloudUploadService(client: http).upload(
      payload: Self.samplePayload,
      to: .dropbox,
      token: "sl.DROPBOX_TOKEN",
      now: Date(timeIntervalSince1970: 200)
    )
    #expect(result.shareURL.absoluteString == "https://www.dropbox.com/s/existing/report.pdf?dl=0")
    #expect(http.requests.count == 3)

    // Non-duplicate 409 must NOT fall back to list_shared_links.
    let other409HTTP = CloudUploadStubHTTPClient(answers: [
      .init(status: 200, body: Data(#"{"path_display":"/report.pdf"}"#.utf8)),
      .init(
        status: 409,
        body: Data(#"{"error":{".tag":"settings_error"},"error_summary":"settings_error"}"#.utf8)
      ),
    ])
    await #expect(throws: CloudUploadError.self) {
      _ = try await CloudUploadService(client: other409HTTP).upload(
        payload: Self.samplePayload,
        to: .dropbox,
        token: "sl.DROPBOX_TOKEN",
        now: Date(timeIntervalSince1970: 200)
      )
    }
    #expect(other409HTTP.requests.count == 2)
  }

  @Test("POSIXCloudUploadFileReader refuses symlinks and directories")
  func posixFileReaderSecurity() async throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("cloud-upload-test-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let regular = tempDir.appendingPathComponent("note.txt")
    try Data("safe content".utf8).write(to: regular)
    let symlink = tempDir.appendingPathComponent("link.txt")
    try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: regular)

    let reader = POSIXCloudUploadFileReader()
    let payload = try await reader.readRegularFile(at: regular, maxBytes: 1024)
    #expect(payload.data == Data("safe content".utf8))

    await #expect(throws: CloudUploadError.symlinkRefused) {
      _ = try await reader.readRegularFile(at: symlink, maxBytes: 1024)
    }

    await #expect(throws: CloudUploadError.fileTooLarge) {
      _ = try await reader.readRegularFile(at: regular, maxBytes: 4)
    }
  }

  @Test("stop() synchronously calls cancelAll() and drops late upload results")
  @MainActor
  func stopCancelsAndDropsLateCallback() async {
    let host = CloudUploadFakeHost()
    let context = PluginContext(
      manifest: CloudUploadPlugin.manifest, host: host, store: InMemoryStore())
    let keychain = CloudUploadFakeKeychain([
      CloudProviderID.googleDrive.keychainItem: "ya29.TEST_TOKEN"
    ])
    let http = CloudUploadStubHTTPClient(answers: [
      .init(
        status: 200,
        body: Data(#"{"id":"1Ab","webViewLink":"https://drive.google.com/file/d/1Ab/view"}"#.utf8),
        delayNanoseconds: 200_000_000
      )
    ])
    let model = CloudUploadModel(
      context: context,
      keychain: keychain,
      httpClient: http,
      fileReader: CloudUploadFakeFileReader(result: .success(Self.samplePayload))
    )
    model.configuration.configuredProviders.insert(.googleDrive)

    model.handleDroppedFiles([URL(fileURLWithPath: "/tmp/report.pdf")])
    #expect(model.isUploading)
    #expect(host.activities[CloudUploadModel.activityKey] != nil)

    model.stop()
    #expect(http.cancelCount == 1)
    #expect(!model.isUploading)
    #expect(model.lastResult == nil)
    #expect(host.activities.isEmpty)
    #expect(host.commands.isEmpty)
  }
}
