/// A player that playback can come from, such as Spotify.
public struct MediaSource: Identifiable, Hashable, Sendable {
  public struct ID: RawRepresentable, Hashable, Sendable {
    public let rawValue: String

    public init(rawValue: String) {
      self.rawValue = rawValue
    }

    public init(_ rawValue: String) {
      self.init(rawValue: rawValue)
    }
  }

  public let id: ID
  public let name: String
  /// SF Symbol name.
  public let systemImage: String

  public init(id: ID, name: String, systemImage: String) {
    self.id = id
    self.name = name
    self.systemImage = systemImage
  }
}
