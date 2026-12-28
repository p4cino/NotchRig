import NotchPluginSDK

/// The plugins a Focus filter can pick from, as plain values for the App Intents layer to wrap.
public enum FocusPluginCatalog {
  public struct Descriptor: Hashable, Sendable {
    public let id: String
    public let name: String
    public let systemImage: String
  }

  /// Stand-in for a plugin that is saved in a Focus but not known right now.
  static let unknownSystemImage = "puzzlepiece.extension"

  /// One descriptor per identifier, in the order asked. A known plugin keeps its name and symbol.
  /// An unknown one (an external plugin that is not running, or one that was removed) still
  /// resolves, under its identifier, so a saved choice is never dropped without the user touching it.
  public static func descriptors(
    for identifiers: [String],
    among manifests: [PluginManifest]
  ) -> [Descriptor] {
    let known = descriptorsByID(manifests)
    var seen = Set<String>()
    return identifiers.compactMap { id in
      guard seen.insert(id).inserted else { return nil }
      return known[id] ?? Descriptor(id: id, name: id, systemImage: unknownSystemImage)
    }
  }

  /// Every plugin once, in the order given: built-in plugins first, then external ones.
  public static func suggestions(from manifests: [PluginManifest]) -> [Descriptor] {
    let known = descriptorsByID(manifests)
    var seen = Set<String>()
    return manifests.compactMap { manifest in
      seen.insert(manifest.id.rawValue).inserted ? known[manifest.id.rawValue] : nil
    }
  }

  private static func descriptorsByID(_ manifests: [PluginManifest]) -> [String: Descriptor] {
    var result: [String: Descriptor] = [:]
    for manifest in manifests where result[manifest.id.rawValue] == nil {
      result[manifest.id.rawValue] = Descriptor(
        id: manifest.id.rawValue, name: manifest.name, systemImage: manifest.systemImage)
    }
    return result
  }
}
