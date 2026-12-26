import Foundation
import NotchPluginSDK
import Observation

/// Identifies the user's own app in the Spotify developer dashboard.
///
/// With PKCE this is a public identifier, not a secret, so it is stored as a preference. Tokens
/// are credentials and belong in a `SpotifyTokenStore`.
struct SpotifyClientID: RawRepresentable, Hashable, Codable, Sendable {
  let rawValue: String

  /// Accepts 32 hexadecimal digits, ignoring surrounding whitespace.
  init?(rawValue: String) {
    let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard value.count == 32, value.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
    self.rawValue = value
  }
}

@Observable
@MainActor
final class SpotifySettings {
  static let clientIDKey = "clientID"

  /// Text as the user typed it. Saved when it is valid or empty.
  var clientIDText: String {
    didSet {
      if clientIDText != oldValue {
        save()
      }
    }
  }

  @ObservationIgnored private let context: PluginContext

  init(context: PluginContext) {
    self.context = context
    let stored = context.preference(SpotifyClientID.self, forKey: Self.clientIDKey)
    clientIDText = stored?.rawValue ?? ""
  }

  var clientID: SpotifyClientID? {
    SpotifyClientID(rawValue: clientIDText)
  }

  var isClientIDInvalid: Bool {
    clientID == nil && !clientIDText.isEmpty
  }

  private func save() {
    guard !isClientIDInvalid else { return }
    do {
      try context.setPreference(clientID, forKey: Self.clientIDKey)
    } catch PluginContextError.inactive {
      // A settings view can outlive the plugin by one update; its last write is obsolete.
    } catch {
      assertionFailure("SpotifyClientID must always be encodable: \(error)")
    }
  }
}
