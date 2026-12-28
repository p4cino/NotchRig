#if os(macOS)
  import AppKit

  extension TasksPlannerPlugin {
    /// The plugin as the app runs it: SwiftData in Application Support, EventKit and the system clock.
    public convenience init() {
      self.init(
        makeStore: { try SwiftDataTaskStore(directory: SwiftDataTaskStore.defaultDirectory()) },
        source: EventKitPlannerSource(),
        reminderSource: EventKitReminderSource(),
        presenter: QuickAddPanelPresenter(),
        environment: .system)
    }
  }

  extension PlannerEnvironment {
    static let system = Self(
      // Follows the user's time zone and region, which can change while the app runs.
      calendar: { .autoupdatingCurrent },
      now: { Date() },
      sleep: { try await Task.sleep(for: .seconds($0), clock: .continuous) },
      observeTimeChanges: { onChange in
        let names: [Notification.Name] = [
          .NSSystemClockDidChange, .NSSystemTimeZoneDidChange,
          NSLocale.currentLocaleDidChangeNotification,
          .NSCalendarDayChanged,
        ]
        await withTaskGroup(of: Void.self) { group in
          for name in names {
            group.addTask {
              let changes = NotificationCenter.default.notifications(named: name).map { _ in }
              for await _ in changes {
                guard !Task.isCancelled else { return }
                await onChange()
              }
            }
          }
        }
      },
      open: { NSWorkspace.shared.open($0) }
    )
  }
#endif
