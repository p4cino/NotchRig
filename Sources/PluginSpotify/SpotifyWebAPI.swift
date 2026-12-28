import Foundation
import PluginMediaCore

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// Reads the queue from `api.spotify.com`.
struct SpotifyWebAPI: SpotifyQueue {
  let transport: SpotifyTransport
  let account: SpotifyAccount

  func upcoming(clientID: SpotifyClientID, now: Date) async throws -> [MediaTrack] {
    do {
      return try await read(clientID: clientID, now: now, forceRefresh: false)
    } catch RetryWithFreshToken.needed {
      // The token looked valid but Spotify refused it: refresh once, then give up.
      return try await read(clientID: clientID, now: now, forceRefresh: true)
    }
  }

  private enum RetryWithFreshToken: Error { case needed }

  private func read(
    clientID: SpotifyClientID, now: Date, forceRefresh: Bool
  ) async throws -> [MediaTrack] {
    let token = try await account.accessToken(for: clientID, now: now, forceRefresh: forceRefresh)
    guard let request = SpotifyTransport.queueRequest(accessToken: token) else {
      throw SpotifyError.blockedRequest
    }
    let (data, response) = try await transport.send(request)
    switch response.statusCode {
    case 200:
      return try SpotifyQueueParser.parse(data)
    case 204:
      return []
    case 401:
      if forceRefresh { throw SpotifyError.reauthorizationRequired }
      throw RetryWithFreshToken.needed
    case 403:
      throw SpotifyError.forbidden
    case 429:
      throw SpotifyError.rateLimited(retryAfter: SpotifyTransport.retryAfter(response))
    default:
      throw SpotifyError.server(status: response.statusCode)
    }
  }
}
