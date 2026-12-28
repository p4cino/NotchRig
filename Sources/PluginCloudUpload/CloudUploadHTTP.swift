import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// Strict HTTPS transport protocol for `PluginCloudUpload`.
public protocol CloudUploadHTTPClient: Sendable {
  /// Sends `request` with `body`, refusing redirects and capping response bytes at
  /// `maxResponseBytes` (throwing `CloudUploadError.responseTooLarge` if exceeded).
  func send(
    _ request: URLRequest,
    body: Data,
    maxResponseBytes: Int
  ) async throws -> (Data, HTTPURLResponse)

  /// Synchronously cancels and invalidates all active sessions (`invalidateAndCancel()`).
  func cancelAll()
}

/// Validates request/response URLs against exact pinned HTTPS hosts and sanitizes errors.
public enum CloudUploadHTTPSecurity {
  public static func isAllowedURL(_ url: URL?, allowedHosts: Set<String>) -> Bool {
    guard
      let url,
      let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
      components.scheme?.lowercased() == "https",
      let host = components.host?.lowercased(),
      !host.hasSuffix("."),
      allowedHosts.contains(host),
      components.user == nil,
      components.password == nil,
      components.port == nil
    else { return false }
    return true
  }

  public static func sanitizedServerMessage(from data: Data, secret: String) -> String {
    guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      return ""
    }
    let message: String
    if let top = object["message"] as? String {
      message = top
    } else if let errorObject = object["error"] as? [String: Any],
      let nested = errorObject["message"] as? String
    {
      message = nested
    } else if let summary = object["error_summary"] as? String {
      message = summary
    } else {
      message = ""
    }
    // Sanitize BEFORE redacting so invisible characters cannot disguise or split a secret.
    return message
      .cloudUploadSanitized
      .cloudUploadRedacting(secret: secret)
      .cloudUploadTruncated(to: 300)
  }

  public static func validatedSend(
    using client: any CloudUploadHTTPClient,
    request: URLRequest,
    body: Data,
    provider: CloudProviderID,
    secret: String
  ) async throws -> (Data, HTTPURLResponse) {
    try await validatedSend(
      using: client, request: request, body: body, allowedHosts: provider.allowedAPIHosts)
  }

  /// Same checks against an explicit host set (the OAuth token and revoke endpoints).
  static func validatedSend(
    using client: any CloudUploadHTTPClient,
    request: URLRequest,
    body: Data,
    allowedHosts: Set<String>
  ) async throws -> (Data, HTTPURLResponse) {
    guard isAllowedURL(request.url, allowedHosts: allowedHosts) else {
      throw CloudUploadError.blockedRequest
    }
    let (data, response): (Data, HTTPURLResponse)
    do {
      (data, response) = try await client.send(
        request,
        body: body,
        maxResponseBytes: CloudUploadConstants.maxResponseBytes
      )
    } catch is CancellationError {
      throw CloudUploadError.cancelled
    } catch let error as URLError where error.code == .cancelled {
      throw CloudUploadError.cancelled
    } catch let error as CloudUploadError {
      throw error
    } catch {
      // Drop underlying transport error text to prevent leaking URLs or headers.
      throw CloudUploadError.network
    }

    guard data.count <= CloudUploadConstants.maxResponseBytes else {
      throw CloudUploadError.responseTooLarge
    }
    if let responseURL = response.url,
      !isAllowedURL(responseURL, allowedHosts: allowedHosts)
    {
      throw CloudUploadError.blockedRequest
    }
    return (data, response)
  }
}
