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

  public var keychainItem: KeychainItem {
    KeychainItem(service: keychainService, account: CloudUploadConstants.keychainAccount)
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
      "Links respect your Google Drive sharing permissions (files are not made public automatically)."
    case .dropbox:
      "Creates or reuses a Dropbox shared link using your OAuth access token."
    }
  }
}

/// Shared constants and strict security limits for `PluginCloudUpload`.
public enum CloudUploadConstants {
  public static let keychainAccount = "oauth-access-token"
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
  public var configuredProviders: Set<CloudProviderID>

  public init(
    selectedProvider: CloudProviderID = .googleDrive,
    configuredProviders: Set<CloudProviderID> = []
  ) {
    self.selectedProvider = selectedProvider
    self.configuredProviders = configuredProviders
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.selectedProvider =
      try container.decodeIfPresent(CloudProviderID.self, forKey: .selectedProvider) ?? .googleDrive
    self.configuredProviders =
      try container.decodeIfPresent(Set<CloudProviderID>.self, forKey: .configuredProviders) ?? []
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

  public var description: String {
    switch self {
    case .notConfigured(let provider):
      "Add a \(provider.title) OAuth access token in Settings › Plugins before uploading."
    case .invalidTokenFormat:
      "Token must be non-empty ASCII text with no spaces or line breaks."
    case .keychain:
      "Could not access the Keychain for the cloud upload token."
    case .unauthorized(let provider):
      "\(provider.title) rejected the OAuth token (it may be expired). Save a new one in Settings."
    case .forbidden:
      "The OAuth token does not have permission to upload or create a shared link."
    case .rateLimited:
      "The cloud provider is rate-limiting requests. Try again shortly."
    case .fileTooLarge:
      "Files larger than 100 MiB cannot be uploaded."
    case .notRegularFile:
      "Only regular files can be uploaded."
    case .symlinkRefused:
      "Symbolic links are refused for security."
    case .fileUnreadable:
      "Could not read the selected file."
    case .unsupportedFileType:
      "This file type is not supported for Cloud Upload."
    case .invalidFileName:
      "The file name contains invalid path characters."
    case .blockedRequest:
      "Refused to send a request to an unexpected host or insecure URL."
    case .responseTooLarge:
      "The provider sent a response larger than the 256 KiB safety limit."
    case .invalidShareURL:
      "The provider returned an invalid or unsafe share link."
    case .server(let status, let message):
      message.isEmpty ? "The provider returned HTTP \(status)." : message
    case .network:
      "Could not reach the cloud provider."
    case .unreadableResponse:
      "The provider returned an unexpected response format."
    case .uploadInProgress:
      "Another upload is already running. Cancel it first."
    case .cancelled:
      "Upload cancelled."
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
