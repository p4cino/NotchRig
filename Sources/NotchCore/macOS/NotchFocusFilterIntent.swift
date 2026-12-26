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
      "Choose which Live Activities appear in the notch during this Focus.")

    @Parameter(title: "Time-sensitive activities only", default: false)
    public var timeSensitiveOnly: Bool

    @Parameter(title: "Prioritize activities for")
    public var context: FocusFilterContext?

    @Dependency private var activities: LiveActivityCoordinator

    public init() {}

    public var displayRepresentation: DisplayRepresentation {
      timeSensitiveOnly ? "Time-sensitive activities only" : "All activities"
    }

    public var policy: FocusFilterPolicy {
      FocusFilterPolicy(
        minimumPriority: timeSensitiveOnly ? .timeSensitive : .ambient,
        context: context?.smartContext
      )
    }

    @MainActor
    public func perform() async throws -> some IntentResult {
      activities.focusPolicy = policy
      return .result()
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
  }
#endif
