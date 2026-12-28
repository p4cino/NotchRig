#if os(macOS)
  import AppKit
  import CryptoKit
  import Foundation
  import PluginKeychain
  import Security

  extension SpotifyServices {
    /// The real network, Keychain, loopback listener, random numbers and browser.
    static var system: SpotifyServices {
      SpotifyServices(
        http: URLSessionSpotifyHTTPClient(),
        keychain: SystemKeychain(),
        listener: NetworkSpotifyCallbackListener(),
        random: SecureSpotifyRandomSource(),
        sha256: { Data(SHA256.hash(data: $0)) },
        openURL: { NSWorkspace.shared.open($0) }
      )
    }
  }

  /// `SecRandomCopyBytes`, with no fallback.
  struct SecureSpotifyRandomSource: SpotifyRandomSource {
    func randomBytes(count: Int) throws -> [UInt8] {
      var bytes = [UInt8](repeating: 0, count: count)
      guard SecRandomCopyBytes(kSecRandomDefault, count, &bytes) == errSecSuccess else {
        throw SpotifyError.randomUnavailable
      }
      return bytes
    }
  }
#endif
