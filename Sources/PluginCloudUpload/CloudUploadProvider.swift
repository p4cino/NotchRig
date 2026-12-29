import Foundation
import PluginKeychain

/// Supported cloud storage providers for quick uploads.
public enum CloudProviderID: String, CaseIterable, Codable, Sendable, Identifiable {
  case googleDrive
  case dropbox

  public var id: String { rawValue }

  public var title: String {
    switch self {
    case .googleDrive: "Google Drive"
    case .dropbox: "Dropbox"
    }
  }

  public var keychainService: String {
    switch self {
    case .googleDrive: "dev.notchhub.cloudupload.gdrive"
    case .dropbox: "dev.notchhub.cloudupload.dropbox"
    }
  }

  /// The access token the user pasted by hand (the manual path).
  public var keychainItem: KeychainItem {
    KeychainItem(service: keychainService, account: CloudUploadConstants.keychainAccount)
  }

  /// JSON token set (access token, refresh token, expiry) written by the OAuth flow.
  var oauthTokenSetItem: KeychainItem {
    KeychainItem(service: keychainService, account: CloudUploadConstants.oauthTokenSetAccount)
  }

  /// Optional client secret that Google issues with a "Desktop app" client; the user enters it.
  var oauthClientSecretItem: KeychainItem {
    KeychainItem(service: keychainService, account: CloudUploadConstants.oauthClientSecretAccount)
  }

  /// Exact pinned upload/API hosts permitted for this provider.
  public var allowedAPIHosts: Set<String> {
    switch self {
    case .googleDrive: ["www.googleapis.com"]
    case .dropbox: ["content.dropboxapi.com", "api.dropboxapi.com"]
    }
  }

  /// Exact HTTPS hosts accepted in returned shareable links.
  public var allowedShareHosts: Set<String> {
    switch self {
    case .googleDrive: ["drive.google.com"]
    case .dropbox: ["www.dropbox.com"]
    }
  }

  public var permissionNote: String {
    switch self {
    case .googleDrive:
      L10n.string(
        "Links respect your Google Drive sharing permissions (files are not made public automatically)."
      )
    case .dropbox:
      L10n.string("Creates or reuses a Dropbox shared link using your OAuth access token.")
    }
  }
}

/// Shared constants and strict security limits for `PluginCloudUpload`.
public enum CloudUploadConstants {
  public static let keychainAccount = "oauth-access-token"
  static let oauthTokenSetAccount = "oauth-token-set"
  static let oauthClientSecretAccount = "oauth-client-secret"
  /// Browser sign-in has to finish within this time or the loopback listener closes.
  static let oauthSignInTimeout: Duration = .seconds(120)
  /// An access token this close to its expiry is refreshed before the request is sent.
  static let oauthRefreshSkew: TimeInterval = 120
  /// 100 MiB hard upload cap.
  public static let maxFileBytes = 100 * 1024 * 1024
  /// 256 KiB hard HTTP response cap.
  public static let maxResponseBytes = 256 * 1024

  /// All exact pinned API hosts across all supported providers.
  public static let allAllowedAPIHosts: Set<String> = [
    "www.googleapis.com",
    "content.dropboxapi.com",
    "api.dropboxapi.com",
  ]

  /// Hosts the app itself contacts: upload/share APIs plus the token and revoke endpoints. The
  /// authorization pages (`accounts.google.com`, `www.dropbox.com`) are only opened in the browser.
  static let allAllowedHTTPHosts: Set<String> = {
    var hosts = allAllowedAPIHosts
    for provider in CloudProviderID.allCases {
      hosts.formUnion(provider.oauthEndpointHosts)
    }
    return hosts
  }()

  /// Narrow set of common uploadable document, image, media, and archive extensions (lowercase,
  /// without leading dot). Never `.anything`.
  public static let supportedFileExtensions: Set<String> = [
    // Documents & data
    "pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "txt", "md", "rtf", "csv", "json", "xml",
    "yaml", "yml", "pages", "numbers", "key", "keynote",
    // Images
    "png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "tiff", "tif", "svg",
    // Audio & video
    "mp3", "m4a", "wav", "flac", "mp4", "mov", "mkv", "webm",
    // Archives & installers
    "zip", "tar", "gz", "tgz", "7z", "dmg",
  ]

  public static func mimeType(forExtension ext: String) -> String {
    switch ext.lowercased() {
    case "pdf": "application/pdf"
    case "txt", "md", "csv": "text/plain"
    case "json": "application/json"
    case "xml": "application/xml"
    case "png": "image/png"
    case "jpg", "jpeg": "image/jpeg"
    case "gif": "image/gif"
    case "webp": "image/webp"
    case "heic", "heif": "image/heic"
    case "svg": "image/svg+xml"
    case "mp3": "audio/mpeg"
    case "m4a": "audio/mp4"
    case "wav": "audio/wav"
    case "mp4": "video/mp4"
    case "mov": "video/quicktime"
    case "webm": "video/webm"
    case "zip": "application/zip"
    default: "application/octet-stream"
    }
  }
}

/// Persisted preferences for `PluginCloudUpload` (NEVER contains OAuth tokens).
public struct CloudUploadConfiguration: Codable, Hashable, Sendable {
  public var selectedProvider: CloudProviderID
  /// Providers that have a manually pasted token in the Keychain.
  public var configuredProviders: Set<CloudProviderID>
  /// Providers connected through the OAuth flow (the tokens themselves are in the Keychain).
  public var oauthConnectedProviders: Set<CloudProviderID>
  /// The user's own OAuth client IDs by provider raw value. A client ID is public, not a secret.
  public var oauthClientIDs: [String: String]

  public init(
    selectedProvider: CloudProviderID = .googleDrive,
    configuredProviders: Set<CloudProviderID> = [],
    oauthConnectedProviders: Set<CloudProviderID> = [],
    oauthClientIDs: [String: String] = [:]
  ) {
    self.selectedProvider = selectedProvider
    self.configuredProviders = configuredProviders
    self.oauthConnectedProviders = oauthConnectedProviders
    self.oauthClientIDs = oauthClientIDs
  }

  /// Whether an upload to `provider` has any credential to try.
  public func hasCredential(for provider: CloudProviderID) -> Bool {
    configuredProviders.contains(provider) || oauthConnectedProviders.contains(provider)
  }

  public func oauthClientID(for provider: CloudProviderID) -> String? {
    oauthClientIDs[provider.rawValue]
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.selectedProvider =
      try container.decodeIfPresent(CloudProviderID.self, forKey: .selectedProvider) ?? .googleDrive
    self.configuredProviders =
      try container.decodeIfPresent(Set<CloudProviderID>.self, forKey: .configuredProviders) ?? []
    self.oauthConnectedProviders =
      try container.decodeIfPresent(Set<CloudProviderID>.self, forKey: .oauthConnectedProviders)
      ?? []
    self.oauthClientIDs =
      try container.decodeIfPresent([String: String].self, forKey: .oauthClientIDs) ?? [:]
  }
}

/// Validated shareable link produced by a completed upload.
public struct CloudUploadResult: Hashable, Sendable {
  public let provider: CloudProviderID
  public let fileName: String
  public let shareURL: URL
  public let uploadedAt: Date

  public init(provider: CloudProviderID, fileName: String, shareURL: URL, uploadedAt: Date) {
    self.provider = provider
    self.fileName = fileName
    self.shareURL = shareURL
    self.uploadedAt = uploadedAt
  }
}

/// Typed user-facing errors for `PluginCloudUpload`. Messages never contain tokens or raw URLs.
public enum CloudUploadError: Error, Hashable, Sendable, CustomStringConvertible {
  case notConfigured(CloudProviderID)
  case invalidTokenFormat
  case keychain
  case unauthorized(CloudProviderID)
  case forbidden
  case rateLimited
  case fileTooLarge
  case notRegularFile
  case symlinkRefused
  case fileUnreadable
  case unsupportedFileType
  case invalidFileName
  case blockedRequest
  case responseTooLarge
  case invalidShareURL
  case server(status: Int, message: String)
  case network
  case unreadableResponse
  case uploadInProgress
  case cancelled
  // OAuth connect / refresh (PLG-UTIL-13). No case carries a code, token or response text.
  case oauthClientIDMissing(CloudProviderID)
  case oauthInvalidClientID
  case oauthBusy
  case oauthBrowserFailed
  case oauthListenerFailed
  case oauthTimedOut
  case oauthDenied
  case oauthCallbackInvalid
  case oauthInsufficientScope(CloudProviderID)
  case oauthRejected(CloudOAuthErrorCode)
  /// The stored grant is dead (revoked or expired refresh token); the user has to connect again.
  case oauthReconnectRequired(CloudProviderID)

  public var description: String {
    switch self {
    case .notConfigured(let provider):
      L10n.format(
        "Connect %@ (or paste an access token) in Settings › Plugins before uploading.",
        provider.title)
    case .invalidTokenFormat:
      L10n.string("Token must be non-empty ASCII text with no spaces or line breaks.")
    case .keychain:
      L10n.string("Could not access the Keychain for the cloud upload token.")
    case .unauthorized(let provider):
      L10n.format(
        "%@ rejected the OAuth token (it may be expired). Save a new one in Settings.",
        provider.title)
    case .forbidden:
      L10n.string("The OAuth token does not have permission to upload or create a shared link.")
    case .rateLimited:
      L10n.string("The cloud provider is rate-limiting requests. Try again shortly.")
    case .fileTooLarge:
      L10n.string("Files larger than 100 MiB cannot be uploaded.")
    case .notRegularFile:
      L10n.string("Only regular files can be uploaded.")
    case .symlinkRefused:
      L10n.string("Symbolic links are refused for security.")
    case .fileUnreadable:
      L10n.string("Could not read the selected file.")
    case .unsupportedFileType:
      L10n.string("This file type is not supported for Cloud Upload.")
    case .invalidFileName:
      L10n.string("The file name contains invalid path characters.")
    case .blockedRequest:
      L10n.string("Refused to send a request to an unexpected host or insecure URL.")
    case .responseTooLarge:
      L10n.string("The provider sent a response larger than the 256 KiB safety limit.")
    case .invalidShareURL:
      L10n.string("The provider returned an invalid or unsafe share link.")
    case .server(let status, let message):
      message.isEmpty ? L10n.format("The provider returned HTTP %lld.", status) : message
    case .network:
      L10n.string("Could not reach the cloud provider.")
    case .unreadableResponse:
      L10n.string("The provider returned an unexpected response format.")
    case .uploadInProgress:
      L10n.string("Another upload is already running. Cancel it first.")
    case .cancelled:
      L10n.string("Upload cancelled.")
    case .oauthClientIDMissing(let provider):
      L10n.format(
        "Enter your own %@ client ID in Settings › Plugins, then press Connect.", provider.title)
    case .oauthInvalidClientID:
      L10n.string(
        "The client ID must be non-empty ASCII text with no spaces or line breaks (256 characters at most)."
      )
    case .oauthBusy:
      L10n.string(
        "Another sign-in or upload is already running. Wait for it or cancel it first.")
    case .oauthBrowserFailed:
      L10n.string("Could not open your browser for sign-in.")
    case .oauthListenerFailed:
      L10n.string("Could not start the local sign-in listener on 127.0.0.1.")
    case .oauthTimedOut:
      L10n.string("Sign-in was not completed within 2 minutes. Press Connect to try again.")
    case .oauthDenied:
      L10n.string("Access was not granted in the browser.")
    case .oauthCallbackInvalid:
      L10n.string("The sign-in response was not valid and was ignored.")
    case .oauthInsufficientScope(let provider):
      L10n.format(
        "%@ did not grant the permissions Notch Hub needs. Connect again and allow them all.",
        provider.title)
    case .oauthRejected(let code):
      code.description
    case .oauthReconnectRequired(let provider):
      L10n.format(
        "%@ access has expired or was revoked. Press Connect to sign in again.", provider.title)
    }
  }
}

/// Validates user-supplied OAuth access tokens before storing them in Keychain.
public enum CloudUploadTokenValidator {
  public static func validate(_ raw: String) -> String? {
    guard !raw.isEmpty else { return nil }
    // Printable ASCII only (0x21...0x7E) — rejects whitespace, CR/LF, control chars, and non-ASCII
    // header-injection bytes.
    guard raw.utf8.allSatisfy({ $0 >= 0x21 && $0 <= 0x7E }) else { return nil }
    return raw
  }
}
