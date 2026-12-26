/// Persisted choice of the user.
struct WaveformPreferences: Codable, Equatable, Sendable {
  static let key = "preferences"

  /// The user pressed Connect. It records an opt-in, not a grant: macOS offers no public way to
  /// read the answer to the System Audio Recording prompt.
  var isConnected = false
  /// `WaveformServices.buildIdentity` when the user pressed Connect. A different build asks again.
  var connectedBuild: String?
}
