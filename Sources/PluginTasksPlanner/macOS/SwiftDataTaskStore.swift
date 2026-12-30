#if os(macOS)
  import Foundation
  import SwiftData

  /// The on-disk format, version 1. **Never edit it after release.**
  ///
  /// To change what is stored:
  /// - Adding an optional property, or one with a default value, is a lightweight migration: add it
  ///   in a new `TasksPlannerSchemaV2` that copies these models with the change.
  /// - Renaming a property uses `@Attribute(originalName:)` in the new version.
  /// - Anything else (a different meaning of a value, a split or merged model) needs a custom
  ///   `MigrationStage` that reads V1 and writes V2.
  /// In every case, append the new schema to `TasksPlannerMigrationPlan.schemas` and its stage to
  /// `stages` (one stage fewer than schemas), and add a test that opens a store written by the
  /// previous version. The `TaskStore` protocol, and so the rest of the plugin, does not change.
  ///
  /// Days are stored as `yyyymmdd` integers in the Gregorian calendar, never as dates, so a stored
  /// day does not depend on a time zone or on the calendar of the user's region.
  enum TasksPlannerSchemaV1: VersionedSchema {
    static let versionIdentifier = Schema.Version(1, 0, 0)

    static var models: [any PersistentModel.Type] {
      [TaskRecord.self, NoteRecord.self]
    }

    @Model
    final class TaskRecord {
      @Attribute(.unique) var id: UUID
      var title: String
      var createdAt: Date
      var dayKey: Int?
      var completedAt: Date?
      var position: Double

      init(
        id: UUID, title: String, createdAt: Date, dayKey: Int?, completedAt: Date?,
        position: Double
      ) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.dayKey = dayKey
        self.completedAt = completedAt
        self.position = position
      }
    }

    @Model
    final class NoteRecord {
      @Attribute(.unique) var id: UUID
      var text: String
      var createdAt: Date
      var updatedAt: Date

      init(id: UUID, text: String, createdAt: Date, updatedAt: Date) {
        self.id = id
        self.text = text
        self.createdAt = createdAt
        self.updatedAt = updatedAt
      }
    }
  }

  enum TasksPlannerMigrationPlan: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] { [TasksPlannerSchemaV1.self] }
    static var stages: [MigrationStage] { [] }
  }

  private typealias TaskRecord = TasksPlannerSchemaV1.TaskRecord
  private typealias NoteRecord = TasksPlannerSchemaV1.NoteRecord

  /// Tasks and notes in a SwiftData store inside one folder on this Mac.
  ///
  /// The store has no CloudKit configuration, so nothing syncs, and the folder is private to the
  /// user. It uses a context of its own with autosave off: a change either is saved by `save()` or
  /// is rolled back, so a failed write can never be saved later by accident.
  @MainActor
  final class SwiftDataTaskStore: TaskStore {
    static let storeFileName = "Tasks.store"

    // Internal, so tests can check the configuration and the rollback.
    let container: ModelContainer
    let context: ModelContext

    /// Opens the store in `directory`, creating it if needed.
    init(directory: URL) throws {
      try FileManager.default.createDirectory(
        at: directory, withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700])
      let schema = Schema(versionedSchema: TasksPlannerSchemaV1.self)
      let configuration = ModelConfiguration(
        schema: schema, url: directory.appending(path: Self.storeFileName),
        cloudKitDatabase: .none)
      container = try ModelContainer(
        for: schema, migrationPlan: TasksPlannerMigrationPlan.self, configurations: configuration)
      context = ModelContext(container)
      context.autosaveEnabled = false
    }

    /// Fails rather than falling back to a temporary folder, which the system may empty.
    static func defaultDirectory() throws -> URL {
      guard
        let base = FileManager.default.urls(
          for: .applicationSupportDirectory, in: .userDomainMask
        ).first
      else { throw CocoaError(.fileNoSuchFile) }
      return
        base
        .appending(path: "NotchRig", directoryHint: .isDirectory)
        .appending(path: "PluginTasksPlanner", directoryHint: .isDirectory)
    }

    func loadTasks() throws -> [PlannerTask] {
      try context.fetch(FetchDescriptor<TaskRecord>()).map(\.value)
    }

    func loadNotes() throws -> [PlannerNote] {
      try context.fetch(FetchDescriptor<NoteRecord>()).map(\.value)
    }

    func save(_ task: PlannerTask) throws {
      try commit {
        if let record = try context.fetch(taskDescriptor(task.id)).first {
          record.apply(task)
        } else {
          context.insert(TaskRecord(task))
        }
      }
    }

    func deleteTasks(_ ids: Set<UUID>) throws {
      let identifiers = Array(ids)
      try commit {
        let doomed = FetchDescriptor<TaskRecord>(
          predicate: #Predicate { identifiers.contains($0.id) })
        for record in try context.fetch(doomed) {
          context.delete(record)
        }
      }
    }

    func save(_ note: PlannerNote) throws {
      try commit {
        if let record = try context.fetch(noteDescriptor(note.id)).first {
          record.apply(note)
        } else {
          context.insert(NoteRecord(note))
        }
      }
    }

    func deleteNote(_ id: UUID) throws {
      try commit {
        for record in try context.fetch(noteDescriptor(id)) {
          context.delete(record)
        }
      }
    }

    /// Runs `changes` and saves, or undoes them all.
    func commit(_ changes: () throws -> Void) throws {
      do {
        try changes()
        try context.save()
      } catch {
        context.rollback()
        throw error
      }
    }

    private func taskDescriptor(_ id: UUID) -> FetchDescriptor<TaskRecord> {
      FetchDescriptor(predicate: #Predicate { $0.id == id })
    }

    private func noteDescriptor(_ id: UUID) -> FetchDescriptor<NoteRecord> {
      FetchDescriptor(predicate: #Predicate { $0.id == id })
    }
  }

  extension TaskRecord {
    fileprivate convenience init(_ task: PlannerTask) {
      self.init(
        id: task.id, title: task.title, createdAt: task.createdAt,
        dayKey: task.scheduledDay?.dayKey, completedAt: task.completedAt,
        position: task.position)
    }

    fileprivate func apply(_ task: PlannerTask) {
      title = task.title
      dayKey = task.scheduledDay?.dayKey
      completedAt = task.completedAt
      position = task.position
    }

    fileprivate var value: PlannerTask {
      PlannerTask(
        id: id, title: title, createdAt: createdAt, scheduledDay: dayKey.flatMap(PlannerDay.init),
        completedAt: completedAt, position: position)
    }
  }

  extension NoteRecord {
    fileprivate convenience init(_ note: PlannerNote) {
      self.init(
        id: note.id, text: note.text, createdAt: note.createdAt, updatedAt: note.updatedAt)
    }

    fileprivate func apply(_ note: PlannerNote) {
      text = note.text
      updatedAt = note.updatedAt
    }

    fileprivate var value: PlannerNote {
      PlannerNote(id: id, text: text, createdAt: createdAt, updatedAt: updatedAt)
    }
  }
#endif
