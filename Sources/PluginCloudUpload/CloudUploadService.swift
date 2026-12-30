import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// Implements Google Drive and Dropbox uploads and validated share-link creation over
/// `CloudUploadHTTPClient`.
public struct CloudUploadService: Sendable {
  static let googleDriveUploadURL = URL(
    string:
      "https://www.googleapis.com/upload/drive/v3/files?uploadType=multipart&fields=id,name,webViewLink"
  )!
  static let dropboxUploadURL = URL(string: "https://content.dropboxapi.com/2/files/upload")!
  static let dropboxCreateLinkURL = URL(
    string: "https://api.dropboxapi.com/2/sharing/create_shared_link_with_settings"
  )!
  static let dropboxListLinksURL = URL(
    string: "https://api.dropboxapi.com/2/sharing/list_shared_links"
  )!

  private let client: any CloudUploadHTTPClient

  public init(client: any CloudUploadHTTPClient) {
    self.client = client
  }

  public func upload(
    payload: CloudUploadFilePayload,
    to provider: CloudProviderID,
    token: String,
    now: Date
  ) async throws -> CloudUploadResult {
    switch provider {
    case .googleDrive:
      let url = try await uploadGoogleDrive(payload: payload, token: token)
      return CloudUploadResult(
        provider: .googleDrive,
        fileName: payload.fileName,
        shareURL: url,
        uploadedAt: now
      )
    case .dropbox:
      let url = try await uploadDropbox(payload: payload, token: token)
      return CloudUploadResult(
        provider: .dropbox,
        fileName: payload.fileName,
        shareURL: url,
        uploadedAt: now
      )
    }
  }

  // MARK: Google Drive

  private func uploadGoogleDrive(
    payload: CloudUploadFilePayload,
    token: String
  ) async throws -> URL {
    let boundary = "NotchRig-\(UUID().uuidString)"
    let metadataJSON = try JSONSerialization.data(withJSONObject: ["name": payload.fileName])

    var body = Data()
    body.append(Data("--\(boundary)\r\n".utf8))
    body.append(Data("Content-Type: application/json; charset=UTF-8\r\n\r\n".utf8))
    body.append(metadataJSON)
    body.append(Data("\r\n--\(boundary)\r\n".utf8))
    body.append(Data("Content-Type: \(payload.mimeType)\r\n\r\n".utf8))
    body.append(payload.data)
    body.append(Data("\r\n--\(boundary)--\r\n".utf8))

    var request = URLRequest(url: Self.googleDriveUploadURL)
    request.httpMethod = "POST"
    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    request.setValue(
      "multipart/related; boundary=\(boundary)",
      forHTTPHeaderField: "Content-Type"
    )
    request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
    request.setValue("NotchRig", forHTTPHeaderField: "User-Agent")

    let (data, response) = try await CloudUploadHTTPSecurity.validatedSend(
      using: client,
      request: request,
      body: body,
      provider: .googleDrive,
      secret: token
    )
    try checkStatus(response.statusCode, data: data, provider: .googleDrive, token: token)

    guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      throw CloudUploadError.unreadableResponse
    }
    if let webViewLink = json["webViewLink"] as? String {
      guard let validated = CloudUploadShareURLValidator.validate(webViewLink, for: .googleDrive)
      else {
        throw CloudUploadError.invalidShareURL
      }
      return validated
    }
    if let id = json["id"] as? String,
      let fallback = CloudUploadShareURLValidator.googleDriveFallbackURL(fileID: id)
    {
      return fallback
    }
    throw CloudUploadError.invalidShareURL
  }

  // MARK: Dropbox

  private func uploadDropbox(
    payload: CloudUploadFilePayload,
    token: String
  ) async throws -> URL {
    let apiArgObject: [String: Any] = [
      "path": "/\(payload.fileName)",
      "mode": "add",
      "autorename": true,
      "mute": false,
    ]
    let apiArgData = try JSONSerialization.data(withJSONObject: apiArgObject)
    let apiArgASCII = CloudUploadHeaderEncoder.escapeNonASCIIForHTTPHeader(
      String(decoding: apiArgData, as: UTF8.self)
    )

    var uploadRequest = URLRequest(url: Self.dropboxUploadURL)
    uploadRequest.httpMethod = "POST"
    uploadRequest.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    uploadRequest.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
    uploadRequest.setValue(apiArgASCII, forHTTPHeaderField: "Dropbox-API-Arg")
    uploadRequest.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
    uploadRequest.setValue("NotchRig", forHTTPHeaderField: "User-Agent")

    let (uploadData, uploadResponse) = try await CloudUploadHTTPSecurity.validatedSend(
      using: client,
      request: uploadRequest,
      body: payload.data,
      provider: .dropbox,
      secret: token
    )
    try checkStatus(uploadResponse.statusCode, data: uploadData, provider: .dropbox, token: token)

    guard
      let uploadJSON = try? JSONSerialization.jsonObject(with: uploadData) as? [String: Any],
      let uploadedPath = (uploadJSON["path_display"] as? String)
        ?? (uploadJSON["path_lower"] as? String),
      uploadedPath.hasPrefix("/")
    else {
      throw CloudUploadError.unreadableResponse
    }

    return try await createOrFetchDropboxSharedLink(path: uploadedPath, token: token)
  }

  private func createOrFetchDropboxSharedLink(path: String, token: String) async throws -> URL {
    let body = try JSONSerialization.data(withJSONObject: ["path": path])
    var request = URLRequest(url: Self.dropboxCreateLinkURL)
    request.httpMethod = "POST"
    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
    request.setValue("NotchRig", forHTTPHeaderField: "User-Agent")

    let (data, response) = try await CloudUploadHTTPSecurity.validatedSend(
      using: client,
      request: request,
      body: body,
      provider: .dropbox,
      secret: token
    )

    if response.statusCode == 409, Self.isDropboxSharedLinkAlreadyExists(data) {
      if let existing = Self.extractExistingDropboxLink(from: data) {
        guard let validated = CloudUploadShareURLValidator.validate(existing, for: .dropbox) else {
          throw CloudUploadError.invalidShareURL
        }
        return validated
      }
      return try await listExistingDropboxSharedLink(path: path, token: token)
    }

    try checkStatus(response.statusCode, data: data, provider: .dropbox, token: token)

    guard
      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let rawURL = json["url"] as? String
    else {
      throw CloudUploadError.unreadableResponse
    }
    guard let validated = CloudUploadShareURLValidator.validate(rawURL, for: .dropbox) else {
      throw CloudUploadError.invalidShareURL
    }
    return validated
  }

  private func listExistingDropboxSharedLink(path: String, token: String) async throws -> URL {
    let body = try JSONSerialization.data(withJSONObject: ["path": path, "direct_only": true])
    var request = URLRequest(url: Self.dropboxListLinksURL)
    request.httpMethod = "POST"
    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
    request.setValue("NotchRig", forHTTPHeaderField: "User-Agent")

    let (data, response) = try await CloudUploadHTTPSecurity.validatedSend(
      using: client,
      request: request,
      body: body,
      provider: .dropbox,
      secret: token
    )
    try checkStatus(response.statusCode, data: data, provider: .dropbox, token: token)

    guard
      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let links = json["links"] as? [[String: Any]],
      let firstURL = links.first?["url"] as? String
    else {
      throw CloudUploadError.unreadableResponse
    }
    guard let validated = CloudUploadShareURLValidator.validate(firstURL, for: .dropbox) else {
      throw CloudUploadError.invalidShareURL
    }
    return validated
  }

  private static func isDropboxSharedLinkAlreadyExists(_ data: Data) -> Bool {
    guard
      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let errorObj = json["error"] as? [String: Any],
      let tag = errorObj[".tag"] as? String
    else { return false }
    return tag == "shared_link_already_exists"
  }

  private static func extractExistingDropboxLink(from data: Data) -> String? {
    guard
      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let errorObj = json["error"] as? [String: Any],
      let existsObj = errorObj["shared_link_already_exists"] as? [String: Any],
      let metadata = existsObj["metadata"] as? [String: Any],
      let url = metadata["url"] as? String
    else { return nil }
    return url
  }

  private func checkStatus(
    _ status: Int,
    data: Data,
    provider: CloudProviderID,
    token: String
  ) throws {
    switch status {
    case 200..<300:
      return
    case 401:
      throw CloudUploadError.unauthorized(provider)
    case 403:
      throw CloudUploadError.forbidden
    case 429:
      throw CloudUploadError.rateLimited
    case 300..<400:
      throw CloudUploadError.blockedRequest
    default:
      let message = CloudUploadHTTPSecurity.sanitizedServerMessage(from: data, secret: token)
      throw CloudUploadError.server(status: status, message: message)
    }
  }
}
