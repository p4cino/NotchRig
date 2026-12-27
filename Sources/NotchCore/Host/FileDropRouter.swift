import Foundation
import NotchPluginSDK

/// One plugin that may take the files being dragged, as a tile of the chooser.
public struct FileDropChoice: Identifiable, Hashable, Sendable {
  public let id: PluginID
  public let title: String
  public let systemImage: String
}

/// Decides where dragged files go. Plain values in and out, so every rule is a unit test.
///
/// A plugin qualifies only if it accepts *every* file. Then:
/// - none qualifies: the drag is refused;
/// - the plugin whose tab is open qualifies and does not require the chooser: it keeps the drop,
///   as it always has;
/// - exactly one qualifies and does not require the chooser: it gets the drop;
/// - otherwise: the user chooses explicitly from the tiles, and the one used last comes first.
struct FileDropRouter {
  struct Candidate {
    let id: PluginID
    let offer: FileDropOffer
  }

  enum Route: Equatable {
    case refuse
    case direct(PluginID)
    case choose([FileDropChoice])
  }

  /// In tab order.
  let candidates: [Candidate]
  /// The plugin shown in the notch, if the notch is open.
  let open: PluginID?
  let lastUsed: PluginID?

  /// `files` empty means the files are not known yet: every candidate qualifies.
  func route(for files: [URL]) -> Route {
    let qualifying = candidates.filter { files.isEmpty || $0.offer.accepts(files) }
    guard let first = qualifying.first else { return .refuse }
    if let open,
      let openCandidate = qualifying.first(where: { $0.id == open }),
      !openCandidate.offer.requiresChooser
    {
      return .direct(open)
    }
    if qualifying.count == 1, !first.offer.requiresChooser { return .direct(first.id) }
    let ordered = qualifying.sorted { lhs, rhs in
      (lhs.id == lastUsed) && (rhs.id != lastUsed)
    }
    return .choose(
      ordered.map {
        FileDropChoice(id: $0.id, title: $0.offer.title, systemImage: $0.offer.systemImage)
      })
  }

  /// Whether `id` may take `files` now.
  func accepts(_ files: [URL], into id: PluginID) -> Bool {
    candidates.first { $0.id == id }?.offer.accepts(files) ?? false
  }
}
