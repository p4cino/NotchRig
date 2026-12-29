/// Display mode for the optional compact notch music visualizer.
enum CompactVisualizerMode: String, CaseIterable, Codable, Identifiable, Sendable {
  /// Disabled: zero compact visualizer activity, capture, or animation.
  case off
  /// Render-server decorative pulse driven solely by playback state (not real audio levels).
  case decorative
  /// Real levels streamed from the Process Tap into the host's lock-free sink while visible.
  case live

  var id: String { rawValue }
}

/// Persisted choice of the user.
struct WaveformPreferences: Codable, Equatable, Sendable {
  static let key = "preferences"

  /// The user pressed Connect. It records an opt-in, not a grant: macOS offers no public way to
  /// read the answer to the System Audio Recording prompt.
  var isConnected = false
  /// `WaveformServices.buildIdentity` when the user pressed Connect. A different build asks again.
  var connectedBuild: String?
  /// Opt-in compact notch visualizer mode. Defaults to `.off` for zero idle cost.
  var compactVisualizerMode: CompactVisualizerMode = .off

  init(
    isConnected: Bool = false,
    connectedBuild: String? = nil,
    compactVisualizerMode: CompactVisualizerMode = .off
  ) {
    self.isConnected = isConnected
    self.connectedBuild = connectedBuild
    self.compactVisualizerMode = compactVisualizerMode
  }

  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    isConnected = try container.decodeIfPresent(Bool.self, forKey: .isConnected) ?? false
    connectedBuild = try container.decodeIfPresent(String.self, forKey: .connectedBuild)
    compactVisualizerMode =
      try container.decodeIfPresent(CompactVisualizerMode.self, forKey: .compactVisualizerMode)
      ?? .off
  }
}
