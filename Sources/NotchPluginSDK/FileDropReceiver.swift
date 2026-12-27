import Foundation

/// What a plugin does with files dropped on the notch, and which files it can take.
///
/// The core uses it to decide where a drop goes: a plugin is offered a drop only if it accepts every
/// file in it. When several plugins qualify, the notch shows a tile for each and the user drops on
/// one of them.
public struct FileDropOffer: Sendable, Hashable {
  /// Which files a plugin can take.
  public enum Accepted: Sendable, Hashable {
    /// Any file or folder.
    case anything
    /// Plain files with one of these name extensions, without the dot, in lowercase. Folders are
    /// not accepted; the core recognises one by its trailing slash, as Finder writes it, so a source
    /// that omits the slash on a folder named like a file could slip through. A plugin reads the
    /// file anyway and must still refuse what it cannot read.
    case fileExtensions(Set<String>)
  }

  /// What the tile says, as a verb or a short noun: "Shelf", "Convert", "Recognize Text".
  public var title: String
  /// SF Symbol name displayed on the drop chooser tile.
  public var systemImage: String
  /// File types eligible for this drop target.
  public var accepted: Accepted
  /// The most files taken in one drop, or `nil` for any number.
  public var maximumFileCount: Int?
  /// When `true`, the plugin never receives a drop automatically — even if its tab is open or it
  /// is the sole qualifying plugin. The user must drop explicitly on its chooser tile.
  ///
  /// Use this for plugins that trigger irreversible or network-egress actions (such as cloud
  /// uploads or LAN transfers) so accidental drops never execute without confirmation.
  public var requiresChooser: Bool

  /// Creates a file drop offer describing which dropped URLs the plugin accepts.
  public init(
    title: String, systemImage: String, accepted: Accepted = .anything,
    maximumFileCount: Int? = nil, requiresChooser: Bool = false
  ) {
    self.title = title
    self.systemImage = systemImage
    self.accepted = accepted
    self.maximumFileCount = maximumFileCount
    self.requiresChooser = requiresChooser
  }

  /// Whether the plugin takes all of `urls`. An empty list is never accepted.
  public func accepts(_ urls: [URL]) -> Bool {
    guard !urls.isEmpty else { return false }
    if let maximumFileCount, urls.count > maximumFileCount { return false }
    switch accepted {
    case .anything:
      return true
    case .fileExtensions(let extensions):
      return urls.allSatisfy {
        !$0.hasDirectoryPath && extensions.contains($0.pathExtension.lowercased())
      }
    }
  }
}

/// Adopted by plugins that accept files dropped on the notch.
///
/// While such a plugin is active, dragging files over the notch expands it. If it is the only plugin
/// that takes those files, or its tab is already open, it is selected and the files go to it.
/// Otherwise the user chooses among the plugins that take them.
@MainActor
public protocol FileDropReceiver: NotchPlugin {
  /// What the plugin takes. By default everything, under the plugin's own short name and icon.
  var fileDropOffer: FileDropOffer { get }

  /// Called once per drop with at least one file URL. The files stay where they are and may be
  /// moved or deleted at any time. The core calls it only with files that `fileDropOffer` accepts.
  func receiveDroppedFiles(_ urls: [URL])
}

extension FileDropReceiver {
  public var fileDropOffer: FileDropOffer {
    FileDropOffer(title: Self.manifest.shortName, systemImage: Self.manifest.systemImage)
  }
}
