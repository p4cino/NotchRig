import Foundation

/// Where tasks and notes live: SwiftData in the app, an in-memory fake in tests.
///
/// Every write either completes or throws and leaves the stored data as it was. `save` inserts a
/// value that is new and replaces one that exists.
@MainActor
protocol TaskStore: AnyObject {
  func loadTasks() throws -> [PlannerTask]
  func loadNotes() throws -> [PlannerNote]
  func save(_ task: PlannerTask) throws
  func deleteTasks(_ ids: Set<UUID>) throws
  func save(_ note: PlannerNote) throws
  func deleteNote(_ id: UUID) throws
}
