#if os(macOS)
  import Foundation
  import NotchPluginSDK
  import NotchTestSupport
  import SwiftData
  import Testing

  @testable import PluginTasksPlanner

  /// The real store, in a real folder that disappears with the test.
  @MainActor
  struct SwiftDataTaskStoreTests {
    private let folder: TemporaryFolder
    private var directory: URL {
      folder.url.appending(path: "Planner", directoryHint: .isDirectory)
    }

    init() throws {
      folder = try TemporaryFolder()
    }

    private func task(
      _ title: String, day: PlannerDay? = nil, done: Date? = nil, position: Double = 1
    ) -> PlannerTask {
      PlannerTask(
        id: UUID(), title: title, createdAt: Date(timeIntervalSinceReferenceDate: 100),
        scheduledDay: day, completedAt: done, position: position)
    }

    // MARK: CRUD

    @Test func savesChangesAndDeletesTasks() throws {
      let store = try SwiftDataTaskStore(directory: directory)
      var item = task("write tests", day: PlannerDay(2026, 1, 14), position: 2.5)
      try store.save(item)
      #expect(try store.loadTasks() == [item])

      item.title = "write more tests"
      item.scheduledDay = nil
      item.completedAt = Date(timeIntervalSinceReferenceDate: 500)
      item.position = -3
      try store.save(item)
      // Saving a task that exists replaces it.
      #expect(try store.loadTasks() == [item])

      let other = task("other")
      try store.save(other)
      try store.deleteTasks([item.id])
      #expect(try store.loadTasks() == [other])
      try store.deleteTasks([UUID()])
      #expect(try store.loadTasks() == [other])
    }

    @Test func savesChangesAndDeletesNotes() throws {
      let store = try SwiftDataTaskStore(directory: directory)
      var note = PlannerNote(
        id: UUID(), text: "line one\nline two", createdAt: Date(timeIntervalSinceReferenceDate: 1),
        updatedAt: Date(timeIntervalSinceReferenceDate: 1))
      try store.save(note)
      note.text = "edited"
      note.updatedAt = Date(timeIntervalSinceReferenceDate: 2)
      try store.save(note)
      #expect(try store.loadNotes() == [note])
      try store.deleteNote(note.id)
      #expect(try store.loadNotes().isEmpty)
    }

    // MARK: Persistence

    @Test func aNewStoreOverTheSameFolderFindsEverything() throws {
      let scheduled = task("scheduled", day: PlannerDay(2026, 12, 31), position: 4)
      let finished = task("finished", done: Date(timeIntervalSinceReferenceDate: 900))
      let note = PlannerNote(
        id: UUID(), text: "keep me", createdAt: Date(timeIntervalSinceReferenceDate: 5),
        updatedAt: Date(timeIntervalSinceReferenceDate: 6))
      do {
        let first = try SwiftDataTaskStore(directory: directory)
        try first.save(scheduled)
        try first.save(finished)
        try first.save(note)
      }

      // As after quitting and starting the app again.
      let second = try SwiftDataTaskStore(directory: directory)
      let loaded = try second.loadTasks()
      #expect(Set(loaded.map(\.id)) == [scheduled.id, finished.id])
      #expect(loaded.first { $0.id == scheduled.id } == scheduled)
      #expect(loaded.first { $0.id == finished.id } == finished)
      #expect(try second.loadNotes() == [note])

      // And it keeps working.
      try second.deleteTasks([finished.id])
      let third = try SwiftDataTaskStore(directory: directory)
      #expect(try third.loadTasks() == [scheduled])
    }

    @Test func thePluginKeepsItsDataAcrossRestarts() async throws {
      let makeStore: @MainActor () throws -> any TaskStore = { [directory] in
        try SwiftDataTaskStore(directory: directory)
      }

      func run(_ work: @MainActor (PlannerFixture, TasksPlannerModel) throws -> Void) async throws {
        let fixture = PlannerFixture()
        let environment = fixture.clock.environment { _ in }
        try fixture.hub.plugins.register(TasksPlannerPlugin.self) {
          TasksPlannerPlugin(
            makeStore: makeStore, source: fixture.source, presenter: fixture.presenter,
            environment: environment)
        }
        fixture.hub.plugins.setEnabled(true, for: fixture.id)
        let model = try fixture.model()
        model.plannerDidAppear()
        await settle()
        try work(fixture, model)
        fixture.hub.plugins.setEnabled(false, for: fixture.id)
        await settle()
      }

      try await run { _, model in
        let id = try model.addTask(title: "survives", on: PlannerDay(2026, 1, 16))
        try model.addTask(title: "inbox")
        try model.setDone(id, false)
        try model.addNote(text: "a note")
      }
      try await run { _, model in
        #expect(model.tasks.map(\.title).sorted() == ["inbox", "survives"])
        #expect(model.board.tasks(on: PlannerDay(2026, 1, 16)).map(\.title) == ["survives"])
        #expect(model.notes.map(\.text) == ["a note"])
        try model.deleteTask(model.tasks.first { $0.title == "inbox" }?.id ?? UUID())
      }
      try await run { _, model in
        #expect(model.tasks.map(\.title) == ["survives"])
      }
    }

    // MARK: Where and how it is stored

    @Test func theStoreStaysInsideItsFolderAndNeverSyncs() throws {
      let store = try SwiftDataTaskStore(directory: directory)
      try store.save(task("local"))

      let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
      #expect(names.contains(SwiftDataTaskStore.storeFileName))
      #expect(try folder.names() == ["Planner"])

      let configuration = try #require(store.container.configurations.first)
      // `CloudKitDatabase` is not `Equatable`, so compare what it describes.
      let describe: (ModelConfiguration.CloudKitDatabase) -> String = { String(describing: $0) }
      #expect(describe(configuration.cloudKitDatabase) == describe(.none))
      #expect(describe(configuration.cloudKitDatabase) != describe(.automatic))
      #expect(configuration.url.deletingLastPathComponent().path == directory.path)
      #expect(!configuration.isStoredInMemoryOnly)
    }

    @Test func theFolderIsPrivateToTheUser() throws {
      _ = try SwiftDataTaskStore(directory: directory)
      let attributes = try FileManager.default.attributesOfItem(atPath: directory.path)
      #expect((attributes[.posixPermissions] as? Int) == 0o700)
    }

    @Test func theDefaultFolderIsInApplicationSupport() throws {
      let path = try SwiftDataTaskStore.defaultDirectory().path
      #expect(path.hasSuffix("/Library/Application Support/NotchHub/PluginTasksPlanner"))
    }

    // MARK: Versioning

    @Test func versionOneIsFrozenAndEveryNewVersionHasAStage() {
      #expect(TasksPlannerSchemaV1.versionIdentifier == Schema.Version(1, 0, 0))
      #expect(
        TasksPlannerMigrationPlan.schemas.count == TasksPlannerMigrationPlan.stages.count + 1)
      #expect(TasksPlannerMigrationPlan.schemas.first is TasksPlannerSchemaV1.Type)
    }

    @Test func versionOneStoresExactlyTheseAttributes() {
      // Changing any of these in place would break the stores of users who already have data.
      // A change belongs in a new schema version with a migration stage.
      let schema = Schema(versionedSchema: TasksPlannerSchemaV1.self)
      var found: [String: Set<String>] = [:]
      for entity in schema.entities {
        found[entity.name] = Set(
          entity.attributes.map { "\($0.name): \(String(describing: $0.valueType))" })
      }
      #expect(
        found == [
          "TaskRecord": [
            "id: UUID", "title: String", "createdAt: Date", "dayKey: Optional<Int>",
            "completedAt: Optional<Date>", "position: Double",
          ],
          "NoteRecord": ["id: UUID", "text: String", "createdAt: Date", "updatedAt: Date"],
        ])
    }

    @Test func identifiersAreUniqueSoASaveCanNeverDuplicateAnItem() throws {
      let schema = Schema(versionedSchema: TasksPlannerSchemaV1.self)
      let entities = Dictionary(uniqueKeysWithValues: schema.entities.map { ($0.name, $0) })
      #expect(Set(entities.keys) == ["TaskRecord", "NoteRecord"])
      for entity in entities.values {
        #expect(entity.uniquenessConstraints == [["id"]])
      }
    }

    // MARK: Failures

    @Test func aFailedChangeIsRolledBackAndNeverSavedLater() throws {
      let store = try SwiftDataTaskStore(directory: directory)
      let kept = task("kept")
      try store.save(kept)

      #expect(throws: FakeStoreFailure.self) {
        try store.commit {
          store.context.insert(
            TasksPlannerSchemaV1.TaskRecord(
              id: UUID(), title: "ghost", createdAt: .now, dayKey: nil, completedAt: nil,
              position: 1))
          throw FakeStoreFailure()
        }
      }
      // The next, unrelated write does not carry the ghost with it.
      try store.save(PlannerNote(id: UUID(), text: "note", createdAt: .now, updatedAt: .now))
      #expect(try store.loadTasks() == [kept])
      #expect(try SwiftDataTaskStore(directory: directory).loadTasks() == [kept])
    }

    @Test func aFolderThatCannotBeCreatedThrowsAndTheModelReportsIt() async throws {
      // A file where the folder should be.
      let blocked = try folder.file("blocked")
      #expect(throws: (any Error).self) { try SwiftDataTaskStore(directory: blocked) }

      let fixture = PlannerFixture()
      let environment = fixture.clock.environment { _ in }
      try fixture.hub.plugins.register(TasksPlannerPlugin.self) {
        TasksPlannerPlugin(
          makeStore: { try SwiftDataTaskStore(directory: blocked) }, source: fixture.source,
          presenter: fixture.presenter, environment: environment)
      }
      fixture.hub.plugins.setEnabled(true, for: fixture.id)
      let model = try fixture.model()
      model.plannerDidAppear()
      await settle()
      #expect(model.storage == .unavailable)
      #expect(throws: PlannerError.storageUnavailable) { try model.addTask(title: "x") }
      // The blocking file was not touched.
      #expect(FileManager.default.fileExists(atPath: blocked.path))
    }
  }
#endif
