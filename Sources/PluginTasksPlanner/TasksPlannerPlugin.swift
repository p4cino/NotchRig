import Foundation
import NotchPluginSDK

#if os(macOS)
  import SwiftUI
#endif

/// Local tasks and quick notes, and a weekly planner that shows calendar events next to them.
///
/// Tasks and notes live in a SwiftData store inside the app's Application Support folder, on this
/// Mac only. Calendar events are read-only context and appear only after the user presses Connect
/// Calendar in the planner. Reminders appear only after the user presses Connect Reminders.
public final class TasksPlannerPlugin: NotchPlugin, TaskCapture {
  public static let manifest = PluginManifest(
    id: PluginID("dev.notchrig.tasks-planner"),
    name: L10n.string("Tasks & Planner"),
    shortName: L10n.string("Tasks"),
    summary: L10n.string(
      "Local tasks and notes, and a weekly planner next to your calendar and reminders."),
    category: .productivity,
    systemImage: "checklist",
    isEnabledByDefault: false,
    permissions: [.calendars, .reminders]
  )

  private(set) var model: TasksPlannerModel?
  private let makeStore: @MainActor () throws -> any TaskStore
  private let source: any PlannerEventSource
  private let reminderSource: any PlannerReminderSource
  private let presenter: any QuickAddPresenting
  private let environment: PlannerEnvironment

  init(
    makeStore: @escaping @MainActor () throws -> any TaskStore,
    source: any PlannerEventSource,
    reminderSource: any PlannerReminderSource = NoOpReminderSource(),
    presenter: any QuickAddPresenting,
    environment: PlannerEnvironment
  ) {
    self.makeStore = makeStore
    self.source = source
    self.reminderSource = reminderSource
    self.presenter = presenter
    self.environment = environment
  }

  public func start(context: PluginContext) {
    model = TasksPlannerModel(
      context: context, makeStore: makeStore, source: source, reminderSource: reminderSource,
      presenter: presenter, environment: environment)
  }

  public func stop() {
    model?.stop()
    model = nil
  }

  // MARK: TaskCapture

  @discardableResult
  public func addTask(title: String, scheduledOn: Date?) throws(TaskCaptureError) -> UUID {
    guard let model else { throw .notRunning }
    do {
      return try model.addTask(title: title, scheduledOn: scheduledOn)
    } catch {
      throw TaskCaptureError(error as? PlannerError ?? .storageUnavailable)
    }
  }

  @discardableResult
  public func addNote(text: String) throws(TaskCaptureError) -> UUID {
    guard let model else { throw .notRunning }
    do {
      return try model.addNote(text: text)
    } catch {
      throw TaskCaptureError(error as? PlannerError ?? .storageUnavailable)
    }
  }

  #if os(macOS)
    public func makeExpandedView() -> AnyView? {
      model.map { AnyView(PlannerView(model: $0)) }
    }
  #endif
}
