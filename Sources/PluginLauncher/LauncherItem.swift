import Foundation

/// Kind of result displayed by `PluginLauncher`.
public enum LauncherItemKind: String, CaseIterable, Codable, Sendable {
  case app
  case snippet
  case systemSetting
  case file

  var displayLabel: String {
    switch self {
    case .app: L10n.string("App")
    case .snippet: L10n.string("Snippet")
    case .systemSetting: L10n.string("Setting")
    case .file: L10n.string("File")
    }
  }

  var actionLabel: String {
    switch self {
    case .app: L10n.string("Open")
    case .snippet: L10n.string("Copy")
    case .systemSetting: L10n.string("Open")
    case .file: L10n.string("Open")
    }
  }

  /// Tie-break order when scores are equal for a non-empty query.
  var rankOrder: Int {
    switch self {
    case .app: 0
    case .snippet: 1
    case .systemSetting: 2
    case .file: 3
    }
  }
}

/// Discovered installed application metadata.
public struct LauncherApplication: Equatable, Hashable, Sendable {
  public let name: String
  public let path: String
  public let bundleIdentifier: String?

  public init(name: String, path: String, bundleIdentifier: String? = nil) {
    self.name = name
    self.path = path
    self.bundleIdentifier = bundleIdentifier
  }

  func asItem() -> LauncherItem {
    let parent = URL(fileURLWithPath: path).deletingLastPathComponent().path
    return LauncherItem(
      id: "app:\(path)",
      kind: .app,
      title: name,
      subtitle: parent,
      keywords: bundleIdentifier.map { [$0] } ?? [],
      systemImage: "app",
      payload: .application(path: path)
    )
  }
}

/// Local file match reported by `FileSearchProvider`.
public struct LauncherFileMatch: Equatable, Hashable, Sendable {
  public let name: String
  public let path: String
  public let isDirectory: Bool

  public init(name: String, path: String, isDirectory: Bool = false) {
    self.name = name
    self.path = path
    self.isDirectory = isDirectory
  }

  func asItem() -> LauncherItem {
    let parent = URL(fileURLWithPath: path).deletingLastPathComponent().path
    return LauncherItem(
      id: "file:\(path)",
      kind: .file,
      title: name,
      subtitle: parent,
      keywords: [],
      systemImage: isDirectory ? "folder" : "doc",
      payload: .file(path: path)
    )
  }
}

/// Unified search result item rendered in `LauncherView` and `LauncherPanel`.
public struct LauncherItem: Identifiable, Equatable, Hashable, Sendable {
  public enum Payload: Equatable, Hashable, Sendable {
    case application(path: String)
    case file(path: String)
    case systemSetting(urlString: String)
    case snippet(id: UUID, body: String)
  }

  public let id: String
  public let kind: LauncherItemKind
  public let title: String
  public let subtitle: String
  public let keywords: [String]
  public let systemImage: String
  public let payload: Payload

  public init(
    id: String,
    kind: LauncherItemKind,
    title: String,
    subtitle: String,
    keywords: [String] = [],
    systemImage: String,
    payload: Payload
  ) {
    self.id = id
    self.kind = kind
    self.title = title
    self.subtitle = subtitle
    self.keywords = keywords
    self.systemImage = systemImage
    self.payload = payload
  }
}
