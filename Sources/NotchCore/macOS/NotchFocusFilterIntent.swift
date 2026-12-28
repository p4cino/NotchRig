#if os(macOS)
  import AppIntents
  import NotchPluginSDK

  /// Lets the user attach Notch Hub behaviour to a macOS Focus in System Settings › Focus.
  ///
  /// The system performs it with the user's values when the Focus turns on, and with the default
  /// values when it turns off.
  public struct NotchFocusFilterIntent: SetFocusFilterIntent {
    public static let title: LocalizedStringResource = "Set Notch Hub Filter"
    public static let description: IntentDescription? = IntentDescription(
      "Choose which plugins and Live Activities appear in the notch during this Focus.")

    @Parameter(title: "Time-sensitive activities only", default: false)
    public var timeSensitiveOnly: Bool

    @Parameter(title: "Prioritize activities for")
    public var context: FocusFilterContext?

    @Parameter(title: "Hide categories")
    public var hiddenCategories: [FocusFilterCategory]?

    @Parameter(
      title: "Hide plugins",
      description:
        "Their tab, commands and activities are hidden while this Focus is on. Nothing is turned off, and everything returns when the Focus ends."
    )
    public var hiddenPlugins: [FocusPluginEntity]?

    @Parameter(title: "Only show plugins")
    public var allowedPlugins: [FocusPluginEntity]?

    @Dependency private var hub: NotchHub

    public init() {}

    public var displayRepresentation: DisplayRepresentation {
      var parts: [String] = []
      if timeSensitiveOnly {
        parts.append("Time-sensitive only")
      }
      if let context {
        parts.append(context.label)
      }
      if let hiddenCategories, !hiddenCategories.isEmpty {
        let labels = hiddenCategories.map(\.label).joined(separator: ", ")
        parts.append("Hide \(labels)")
      }
      if let hiddenPlugins, !hiddenPlugins.isEmpty {
        parts.append("Hide \(Self.pluginSummary(hiddenPlugins))")
      }
      if let allowedPlugins, !allowedPlugins.isEmpty {
        parts.append("Only \(Self.pluginSummary(allowedPlugins))")
      }
      if parts.isEmpty {
        return "All plugins and activities"
      }
      return DisplayRepresentation(title: "\(parts.joined(separator: " · "))")
    }

    public var policy: FocusFilterPolicy {
      FocusFilterPolicy(
        timeSensitiveOnly: timeSensitiveOnly,
        context: context?.smartContext,
        hiddenCategories: hiddenCategories?.map(\.pluginCategory),
        hiddenPlugins: hiddenPlugins?.map(\.pluginID),
        allowedPlugins: allowedPlugins?.map(\.pluginID)
      )
    }

    @MainActor
    public func perform() async throws -> some IntentResult {
      hub.focusPolicy = policy
      return .result()
    }

    private static func pluginSummary(_ plugins: [FocusPluginEntity]) -> String {
      if plugins.count <= 2 {
        return plugins.map(\.name).joined(separator: ", ")
      }
      return "\(plugins.count) plugins"
    }
  }

  public enum FocusFilterCategory: String, AppEnum, CaseIterable, Sendable {
    case communication
    case developer
    case media
    case productivity
    case system

    public static let typeDisplayRepresentation: TypeDisplayRepresentation = "Plugin Category"
    public static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
      .communication: "Communication",
      .developer: "Developer",
      .media: "Media",
      .productivity: "Productivity",
      .system: "System",
    ]

    public var pluginCategory: PluginCategory {
      switch self {
      case .communication: .communication
      case .developer: .developer
      case .media: .media
      case .productivity: .productivity
      case .system: .system
      }
    }

    fileprivate var label: String {
      switch self {
      case .communication: "Communication"
      case .developer: "Developer"
      case .media: "Media"
      case .productivity: "Productivity"
      case .system: "System"
      }
    }
  }

  public enum FocusFilterContext: String, AppEnum {
    case development
    case focus
    case media
    case meeting

    public static let typeDisplayRepresentation: TypeDisplayRepresentation = "Smart Context"
    public static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
      .development: "Development",
      .focus: "Deep Focus",
      .media: "Media",
      .meeting: "Meetings",
    ]

    var smartContext: SmartContext {
      switch self {
      case .development: .development
      case .focus: .focus
      case .media: .media
      case .meeting: .meeting
      }
    }

    fileprivate var label: String {
      switch self {
      case .development: "Development"
      case .focus: "Deep Focus"
      case .media: "Media"
      case .meeting: "Meetings"
      }
    }
  }

  public struct FocusPluginEntity: AppEntity, Hashable, Sendable {
    public static let typeDisplayRepresentation: TypeDisplayRepresentation = "Plugin"
    public static let defaultQuery = FocusPluginQuery()

    public let id: String
    public let name: String
    public let systemImage: String

    public var pluginID: PluginID { PluginID(id) }

    public init(id: String, name: String, systemImage: String) {
      self.id = id
      self.name = name
      self.systemImage = systemImage
    }

    public init(manifest: PluginManifest) {
      self.init(
        id: manifest.id.rawValue,
        name: manifest.name,
        systemImage: manifest.systemImage
      )
    }

    init(descriptor: FocusPluginCatalog.Descriptor) {
      self.init(id: descriptor.id, name: descriptor.name, systemImage: descriptor.systemImage)
    }

    public var displayRepresentation: DisplayRepresentation {
      DisplayRepresentation(title: "\(name)", image: .init(systemName: systemImage))
    }
  }

  public struct FocusPluginQuery: EntityQuery {
    @Dependency private var hub: NotchHub

    public init() {}

    /// Resolves every saved identifier, also for a plugin that is not around right now (an
    /// external one that is not running, or was removed), so that a hidden plugin is not silently
    /// dropped from the Focus and shows up again when it returns.
    @MainActor
    public func entities(for identifiers: [String]) async throws -> [FocusPluginEntity] {
      FocusPluginCatalog.descriptors(for: identifiers, among: hub.focusSelectablePlugins)
        .map(FocusPluginEntity.init(descriptor:))
    }

    @MainActor
    public func suggestedEntities() async throws -> [FocusPluginEntity] {
      FocusPluginCatalog.suggestions(from: hub.focusSelectablePlugins)
        .map(FocusPluginEntity.init(descriptor:))
    }
  }
#endif
