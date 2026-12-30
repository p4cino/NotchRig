#if os(macOS)
  import Foundation
  import SQLite3
  import Testing

  @testable import PluginAIQuota

  /// A scratch folder with made-up conversation databases. Nothing here is real user data.
  private final class AIUsageScratch {
    let root: URL

    init() throws {
      root = FileManager.default.temporaryDirectory
        .appending(path: "AIUsageSQLite-\(UUID().uuidString)", directoryHint: .isDirectory)
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    func url(_ name: String) -> URL { root.appending(path: name, directoryHint: .notDirectory) }

    /// Creates `<name>.db` with `statements` run in order; returns the open handle when `keepOpen`.
    @discardableResult
    func makeDatabase(
      _ name: String, wal: Bool = false, keepOpen: Bool = false, checkpoint: Bool = false,
      _ statements: [String], blobs: [(Int, [UInt8]?)] = []
    ) throws -> OpaquePointer? {
      var handle: OpaquePointer?
      guard sqlite3_open(url(name + ".db").path, &handle) == SQLITE_OK, let db = handle else {
        throw CocoaError(.fileWriteUnknown)
      }
      if wal { sqlite3_exec(db, "PRAGMA journal_mode=WAL", nil, nil, nil) }
      for statement in statements {
        guard sqlite3_exec(db, statement, nil, nil, nil) == SQLITE_OK else {
          sqlite3_close(db)
          throw CocoaError(.fileWriteUnknown)
        }
      }
      for (index, blob) in blobs {
        var statement: OpaquePointer?
        sqlite3_prepare_v2(
          db, "INSERT INTO gen_metadata (idx, data) VALUES (?1, ?2)", -1, &statement, nil)
        sqlite3_bind_int64(statement, 1, Int64(index))
        if let blob {
          _ = blob.withUnsafeBytes {
            sqlite3_bind_blob(statement, 2, $0.baseAddress, Int32(blob.count), nil)
          }
        } else {
          sqlite3_bind_null(statement, 2)
        }
        sqlite3_step(statement)
        sqlite3_finalize(statement)
      }
      if checkpoint { sqlite3_exec(db, "PRAGMA wal_checkpoint(TRUNCATE)", nil, nil, nil) }
      if keepOpen { return db }
      sqlite3_close(db)
      return nil
    }

    static let schema =
      "CREATE TABLE `gen_metadata` (`idx` integer,`data` blob,`size` integer NOT NULL DEFAULT 0,PRIMARY KEY (`idx`))"
  }

  @Suite("SQLiteAntigravityStore")
  struct SQLiteAntigravityStoreTests {
    private func rows(
      _ store: SQLiteAntigravityStore, _ key: String, maximumRows: Int = 100,
      maximumBytes: Int = 1_000
    ) throws -> [[UInt8]] {
      var result: [[UInt8]] = []
      try store.enumerateGenerationBlobs(
        of: key, maximumRows: maximumRows, maximumBytes: maximumBytes
      ) {
        result.append($0)
        return true
      }
      return result
    }

    // MARK: Discovery

    @Test func listsOnlyRegularConversationDatabases() throws {
      let scratch = try AIUsageScratch()
      try scratch.makeDatabase("aaaa-1111", [AIUsageScratch.schema])
      try scratch.makeDatabase("bbbb-2222", [AIUsageScratch.schema])
      try scratch.makeDatabase("bad name", [AIUsageScratch.schema])
      try scratch.makeDatabase(".hidden", [AIUsageScratch.schema])
      try Data("x".utf8).write(to: scratch.url("notes.txt"))
      try FileManager.default.createDirectory(
        at: scratch.url("folder.db"), withIntermediateDirectories: false)
      try FileManager.default.createSymbolicLink(
        at: scratch.url("link-3333.db"), withDestinationURL: scratch.url("aaaa-1111.db"))

      let files = try SQLiteAntigravityStore(root: scratch.root).conversations(limits: .standard)
      #expect(Set(files.map(\.key)) == ["aaaa-1111", "bbbb-2222"])
    }

    @Test func theFingerprintIncludesTheWriteAheadLog() throws {
      let scratch = try AIUsageScratch()
      try scratch.makeDatabase("aaaa-1111", [AIUsageScratch.schema])
      let store = SQLiteAntigravityStore(root: scratch.root)
      let before = try #require(try store.conversations(limits: .standard).first).fingerprint

      try Data(repeating: 0, count: 4_096).write(to: scratch.url("aaaa-1111.db-wal"))
      try FileManager.default.setAttributes(
        [.modificationDate: Date().addingTimeInterval(120)],
        ofItemAtPath: scratch.url("aaaa-1111.db-wal").path)
      let after = try #require(try store.conversations(limits: .standard).first).fingerprint

      #expect(after.size == before.size + 4_096)
      #expect(after.modified > before.modified)
    }

    @Test func aWriteAheadLogThatIsALinkIsIgnored() throws {
      let scratch = try AIUsageScratch()
      try scratch.makeDatabase("aaaa-1111", [AIUsageScratch.schema])
      try Data(repeating: 0, count: 4_096).write(to: scratch.url("elsewhere"))
      try FileManager.default.createSymbolicLink(
        at: scratch.url("aaaa-1111.db-wal"), withDestinationURL: scratch.url("elsewhere"))
      let store = SQLiteAntigravityStore(root: scratch.root)
      let size = try #require(try store.conversations(limits: .standard).first).fingerprint.size
      let attributes = try FileManager.default.attributesOfItem(
        atPath: scratch.url("aaaa-1111.db").path)
      #expect(size == Int64(attributes[.size] as? Int ?? -1))
    }

    @Test func theFileCapLimitsTheListing() throws {
      let scratch = try AIUsageScratch()
      for index in 0..<5 { try scratch.makeDatabase("c-\(index)", [AIUsageScratch.schema]) }
      var limits = UsageScanLimits.standard
      limits.maximumFiles = 3
      #expect(
        try SQLiteAntigravityStore(root: scratch.root).conversations(limits: limits).count == 3)
    }

    @Test func aMissingFolderMeansTheToolIsNotInstalled() throws {
      let scratch = try AIUsageScratch()
      let store = SQLiteAntigravityStore(root: scratch.url("nothing-here"))
      #expect(throws: UsageSourceError.notInstalled) { try store.conversations(limits: .standard) }
      try Data("x".utf8).write(to: scratch.url("a-file"))
      #expect(throws: UsageSourceError.notInstalled) {
        try SQLiteAntigravityStore(root: scratch.url("a-file")).conversations(limits: .standard)
      }
    }

    @Test func theFolderItselfMayBeALink() throws {
      let scratch = try AIUsageScratch()
      let inner = try AIUsageScratch()
      try inner.makeDatabase("aaaa-1111", [AIUsageScratch.schema], blobs: [(0, [5])])
      try FileManager.default.createSymbolicLink(
        at: scratch.url("link"), withDestinationURL: inner.root)

      let files = try SQLiteAntigravityStore(root: scratch.url("link")).conversations(
        limits: .standard)
      #expect(files.map(\.key) == ["aaaa-1111"])
      #expect(try rows(SQLiteAntigravityStore(root: scratch.url("link")), "aaaa-1111") == [[5]])
    }

    @Test(arguments: ["", "../x", "a/b", "a b", "x.db", String(repeating: "a", count: 65), "é"])
    func keysThatAreNotFileNamesAreRefused(key: String) throws {
      #expect(!SQLiteAntigravityStore.isValidKey(key))
      let scratch = try AIUsageScratch()
      #expect(throws: UsageSourceError.unreadable) {
        try rows(SQLiteAntigravityStore(root: scratch.root), key)
      }
    }

    // MARK: Rows

    @Test func readsTheBlobsInIndexOrder() throws {
      let scratch = try AIUsageScratch()
      try scratch.makeDatabase(
        "conv", [AIUsageScratch.schema], blobs: [(2, [3, 3]), (0, [1]), (1, [2, 2])])
      let result = try rows(SQLiteAntigravityStore(root: scratch.root), "conv")
      #expect(result == [[1], [2, 2], [3, 3]])
    }

    @Test func aBlobOverTheLimitAndANullArriveEmptyAndAreNotRead() throws {
      let scratch = try AIUsageScratch()
      try scratch.makeDatabase(
        "conv", [AIUsageScratch.schema],
        blobs: [(0, [1, 2, 3]), (1, [UInt8](repeating: 9, count: 50)), (2, nil)])
      let result = try rows(SQLiteAntigravityStore(root: scratch.root), "conv", maximumBytes: 10)
      #expect(result == [[1, 2, 3], [], []])
    }

    @Test func theRowCapStopsTheRead() throws {
      let scratch = try AIUsageScratch()
      try scratch.makeDatabase(
        "conv", [AIUsageScratch.schema], blobs: (0..<10).map { ($0, [UInt8($0)]) })
      #expect(
        try rows(SQLiteAntigravityStore(root: scratch.root), "conv", maximumRows: 4).count == 4)
    }

    @Test func theBodyCanStopTheRead() throws {
      let scratch = try AIUsageScratch()
      try scratch.makeDatabase(
        "conv", [AIUsageScratch.schema], blobs: (0..<10).map { ($0, [UInt8($0)]) })
      var seen = 0
      try SQLiteAntigravityStore(root: scratch.root).enumerateGenerationBlobs(
        of: "conv", maximumRows: 100, maximumBytes: 100
      ) { _ in
        seen += 1
        return seen < 3
      }
      #expect(seen == 3)
    }

    @Test func aDatabaseWithoutTheTableHasNothingToRead() throws {
      let scratch = try AIUsageScratch()
      try scratch.makeDatabase("conv", ["CREATE TABLE other (a integer)"])
      #expect(try rows(SQLiteAntigravityStore(root: scratch.root), "conv").isEmpty)
    }

    @Test func aFileThatIsNotADatabaseIsUnreadable() throws {
      let scratch = try AIUsageScratch()
      try Data(repeating: 0x41, count: 5_000).write(to: scratch.url("conv.db"))
      #expect(throws: UsageSourceError.unreadable) {
        try rows(SQLiteAntigravityStore(root: scratch.root), "conv")
      }
    }

    @Test func aMissingDatabaseIsUnreadable() throws {
      let scratch = try AIUsageScratch()
      #expect(throws: UsageSourceError.unreadable) {
        try rows(SQLiteAntigravityStore(root: scratch.root), "absent")
      }
    }

    @Test func aDatabaseThatIsALinkIsNotOpened() throws {
      let scratch = try AIUsageScratch()
      let other = try AIUsageScratch()
      try other.makeDatabase("real", [AIUsageScratch.schema], blobs: [(0, [1])])
      try FileManager.default.createSymbolicLink(
        at: scratch.url("conv.db"), withDestinationURL: other.url("real.db"))
      #expect(throws: UsageSourceError.unreadable) {
        try rows(SQLiteAntigravityStore(root: scratch.root), "conv")
      }
    }

    @Test func otherTablesAreNeverRead() throws {
      let scratch = try AIUsageScratch()
      try scratch.makeDatabase(
        "conv",
        [
          "CREATE TABLE secret (idx integer, data blob)",
          "INSERT INTO secret VALUES (0, x'AABB')",
          "CREATE VIEW gen_metadata AS SELECT idx, data FROM secret",
        ])
      // A view that points at another table is refused by the authorizer: nothing comes back.
      #expect(try rows(SQLiteAntigravityStore(root: scratch.root), "conv").isEmpty)
    }

    @Test func aTriggerOrFunctionInTheSchemaCannotRun() throws {
      let scratch = try AIUsageScratch()
      try scratch.makeDatabase(
        "conv",
        [
          AIUsageScratch.schema,
          "CREATE TABLE log (x)",
          "CREATE TRIGGER t AFTER INSERT ON gen_metadata BEGIN INSERT INTO log VALUES (1); END",
        ], blobs: [(0, [1])])
      #expect(try rows(SQLiteAntigravityStore(root: scratch.root), "conv") == [[1]])
    }

    @Test func readingLeavesTheDatabaseFileUnchanged() throws {
      let scratch = try AIUsageScratch()
      try scratch.makeDatabase("conv", [AIUsageScratch.schema], blobs: [(0, [1, 2, 3])])
      let before = try Data(contentsOf: scratch.url("conv.db"))
      let attributes = try FileManager.default.attributesOfItem(atPath: scratch.url("conv.db").path)
      _ = try rows(SQLiteAntigravityStore(root: scratch.root), "conv")
      #expect(try Data(contentsOf: scratch.url("conv.db")) == before)
      let after = try FileManager.default.attributesOfItem(atPath: scratch.url("conv.db").path)
      #expect(after[.modificationDate] as? Date == attributes[.modificationDate] as? Date)
    }

    private func listing(_ scratch: AIUsageScratch) throws -> [String] {
      try FileManager.default.contentsOfDirectory(atPath: scratch.root.path).sorted()
    }

    @Test func aCleanlyClosedWALDatabaseIsReadWithoutCreatingAnyFile() throws {
      let scratch = try AIUsageScratch()
      // What Antigravity leaves after it quit cleanly: a WAL database, fully checkpointed, with no
      // sidecar files (SQLite on macOS may leave them, so they are removed here).
      try scratch.makeDatabase(
        "conv", wal: true, checkpoint: true, [AIUsageScratch.schema], blobs: [(0, [4, 2])])
      try? FileManager.default.removeItem(at: scratch.url("conv.db-wal"))
      try? FileManager.default.removeItem(at: scratch.url("conv.db-shm"))
      let before = try listing(scratch)
      #expect(before == ["conv.db"])

      #expect(try rows(SQLiteAntigravityStore(root: scratch.root), "conv") == [[4, 2]])
      #expect(try listing(scratch) == before)
    }

    /// A WAL database that a writer still has open: frames are in `-wal`, and `-shm` exists.
    private func liveDatabase(_ scratch: AIUsageScratch, blobs: [(Int, [UInt8]?)]) throws
      -> OpaquePointer
    {
      try #require(
        try scratch.makeDatabase(
          "conv", wal: true, keepOpen: true, [AIUsageScratch.schema], blobs: blobs))
    }

    private func contents(_ scratch: AIUsageScratch) throws -> [String: Data] {
      var result: [String: Data] = [:]
      for name in try listing(scratch) { result[name] = try Data(contentsOf: scratch.url(name)) }
      return result
    }

    @Test func aWriteAheadLogWithFramesIsReadFromACopyAndTheOriginalsAreUntouched() throws {
      let scratch = try AIUsageScratch()
      let snapshots = try AIUsageScratch()
      let writer = try liveDatabase(scratch, blobs: [(0, [7, 7]), (1, [8])])
      defer { sqlite3_close(writer) }
      let before = try contents(scratch)
      #expect(before.keys.contains("conv.db-wal"))
      #expect((before["conv.db-wal"]?.count ?? 0) > 0)
      #expect(before.keys.contains("conv.db-shm"))

      let store = SQLiteAntigravityStore(root: scratch.root, snapshotParent: snapshots.root)
      #expect(try rows(store, "conv") == [[7, 7], [8]])

      // Byte for byte the same: no file created, and neither the database, the log nor the
      // shared-memory index of the other app was written.
      #expect(try contents(scratch) == before)
      #expect(try listing(snapshots).isEmpty)  // and the copy is gone
    }

    @Test func aWriteAheadLogThatIsEmptyIsReadInPlaceWithoutTouchingTheSharedMemory() throws {
      let scratch = try AIUsageScratch()
      try scratch.makeDatabase(
        "conv", wal: true, checkpoint: true, [AIUsageScratch.schema], blobs: [(0, [1])])
      try? FileManager.default.removeItem(at: scratch.url("conv.db-wal"))
      try? FileManager.default.removeItem(at: scratch.url("conv.db-shm"))
      try Data().write(to: scratch.url("conv.db-wal"))
      try Data(repeating: 0xAB, count: 32_768).write(to: scratch.url("conv.db-shm"))
      let before = try contents(scratch)
      let snapshots = try AIUsageScratch()

      let store = SQLiteAntigravityStore(root: scratch.root, snapshotParent: snapshots.root)
      #expect(try rows(store, "conv") == [[1]])
      #expect(try contents(scratch) == before)
      #expect(try listing(snapshots).isEmpty)
    }

    @Test func aSharedMemoryFileWithoutALogIsIgnoredAndLeftAlone() throws {
      let scratch = try AIUsageScratch()
      try scratch.makeDatabase(
        "conv", wal: true, checkpoint: true, [AIUsageScratch.schema], blobs: [(0, [1])])
      try? FileManager.default.removeItem(at: scratch.url("conv.db-wal"))
      try Data(repeating: 0xCD, count: 32_768).write(to: scratch.url("conv.db-shm"))
      let before = try contents(scratch)

      #expect(try rows(SQLiteAntigravityStore(root: scratch.root), "conv") == [[1]])
      #expect(try contents(scratch) == before)
    }

    @Test func aWriteAheadLogThatIsALinkIsRefused() throws {
      let scratch = try AIUsageScratch()
      try scratch.makeDatabase(
        "conv", wal: true, checkpoint: true, [AIUsageScratch.schema], blobs: [(0, [1])])
      try? FileManager.default.removeItem(at: scratch.url("conv.db-wal"))
      try Data(repeating: 1, count: 64).write(to: scratch.url("elsewhere"))
      try FileManager.default.createSymbolicLink(
        at: scratch.url("conv.db-wal"), withDestinationURL: scratch.url("elsewhere"))
      #expect(throws: UsageSourceError.unreadable) {
        try rows(SQLiteAntigravityStore(root: scratch.root), "conv")
      }
    }

    @Test func aSnapshotBiggerThanTheLimitIsNotMade() throws {
      let scratch = try AIUsageScratch()
      let snapshots = try AIUsageScratch()
      let writer = try liveDatabase(scratch, blobs: [(0, [1])])
      defer { sqlite3_close(writer) }
      let store = SQLiteAntigravityStore(
        root: scratch.root, maximumSnapshotBytes: 100, snapshotParent: snapshots.root)
      #expect(throws: UsageSourceError.unreadable) { try rows(store, "conv") }
      #expect(try listing(snapshots).isEmpty)
    }

    @Test func aTextCellIsNotMistakenForABlobWhateverItsLength() throws {
      let scratch = try AIUsageScratch()
      // `length` of TEXT stops at the first NUL, so this cell claims to be 1 long.
      try scratch.makeDatabase(
        "conv",
        [
          AIUsageScratch.schema,
          "INSERT INTO gen_metadata (idx, data) VALUES (0, 'a' || char(0) || hex(randomblob(3000)))",
          "INSERT INTO gen_metadata (idx, data) VALUES (1, x'0102')",
        ])
      let result = try rows(SQLiteAntigravityStore(root: scratch.root), "conv", maximumBytes: 100)
      #expect(result == [[], [1, 2]])
    }

    @Test func aDatabaseThatChangesWhileItIsReadInPlaceIsNotTrusted() throws {
      let scratch = try AIUsageScratch()
      try scratch.makeDatabase(
        "conv", [AIUsageScratch.schema], blobs: (0..<5).map { ($0, [UInt8($0)]) })
      let store = SQLiteAntigravityStore(root: scratch.root)
      var seen = 0
      #expect(throws: UsageSourceError.unreadable) {
        try store.enumerateGenerationBlobs(of: "conv", maximumRows: 10, maximumBytes: 100) { _ in
          seen += 1
          // The owner checkpoints in the middle of the read.
          try? FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(500)],
            ofItemAtPath: scratch.url("conv.db").path)
          return true
        }
      }
      #expect(seen > 0)
    }

    @Test func aRenamedColumnIsAnErrorNotAnEmptyConversation() throws {
      let scratch = try AIUsageScratch()
      try scratch.makeDatabase("conv", ["CREATE TABLE gen_metadata (idx integer, payload blob)"])
      #expect(throws: UsageSourceError.unreadable) {
        try rows(SQLiteAntigravityStore(root: scratch.root), "conv")
      }
    }

    @Test func aFolderAnEarlierRunLeftBehindIsRemovedButAFreshOneIsNot() throws {
      let scratch = try AIUsageScratch()
      let snapshots = try AIUsageScratch()
      let stale = snapshots.url("NotchHubUsage-stale")
      let fresh = snapshots.url("NotchHubUsage-fresh")
      let other = snapshots.url("somebody-elses")
      let target = try AIUsageScratch()
      for folder in [stale, fresh, other] {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data("x".utf8).write(to: folder.appending(path: "f"))
      }
      try FileManager.default.setAttributes(
        [.modificationDate: Date().addingTimeInterval(-7_200)], ofItemAtPath: stale.path)
      try FileManager.default.setAttributes(
        [.modificationDate: Date().addingTimeInterval(-7_200)], ofItemAtPath: other.path)
      // A link with the right name is not followed and not removed through.
      try FileManager.default.createSymbolicLink(
        at: snapshots.url("NotchHubUsage-link"), withDestinationURL: target.root)
      let writer = try liveDatabase(scratch, blobs: [(0, [1])])
      defer { sqlite3_close(writer) }

      let store = SQLiteAntigravityStore(root: scratch.root, snapshotParent: snapshots.root)
      #expect(try rows(store, "conv") == [[1]])

      #expect(!FileManager.default.fileExists(atPath: stale.path))
      #expect(FileManager.default.fileExists(atPath: fresh.path))
      #expect(FileManager.default.fileExists(atPath: other.path))
      #expect(FileManager.default.fileExists(atPath: target.root.path))
    }

    @Test func aQueryThatOutlastsTheDeadlineIsInterrupted() throws {
      let scratch = try AIUsageScratch()
      try scratch.makeDatabase(
        "conv", [AIUsageScratch.schema], blobs: (0..<500).map { ($0, [UInt8($0 % 200)]) })
      let store = SQLiteAntigravityStore(root: scratch.root, queryDeadline: -1)
      #expect(throws: UsageSourceError.unreadable) { try rows(store, "conv", maximumRows: 1_000) }
      // With the normal deadline the same database reads fine.
      #expect(
        try rows(SQLiteAntigravityStore(root: scratch.root), "conv", maximumRows: 1_000).count
          == 500)
    }

    @Test func whenTooManyFilesExistTheNewestAreKept() throws {
      let scratch = try AIUsageScratch()
      for index in 0..<6 {
        try scratch.makeDatabase("c-\(index)", [AIUsageScratch.schema])
        try FileManager.default.setAttributes(
          [.modificationDate: Date(timeIntervalSince1970: 1_700_000_000 + Double(index) * 1_000)],
          ofItemAtPath: scratch.url("c-\(index).db").path)
      }
      var limits = UsageScanLimits.standard
      limits.maximumFiles = 3
      let files = try SQLiteAntigravityStore(root: scratch.root).conversations(limits: limits)
      #expect(Set(files.map(\.key)) == ["c-5", "c-4", "c-3"])
    }

    @Test func rowsStillInTheWriteAheadLogAreSeen() throws {
      let scratch = try AIUsageScratch()
      let writer = try #require(
        try scratch.makeDatabase(
          "conv", wal: true, keepOpen: true, [AIUsageScratch.schema], blobs: [(0, [7, 7])]))
      defer { sqlite3_close(writer) }
      // The writer is still open, so the row is in the `-wal` file, not in the database file.
      #expect(try rows(SQLiteAntigravityStore(root: scratch.root), "conv") == [[7, 7]])
    }

    @Test func aPathWithQueryCharactersCannotAddOptions() {
      let url = URL(fileURLWithPath: "/tmp/a?b#c%d.db")
      #expect(SQLiteAntigravityStore.readOnlyURI(for: url) == "file:/tmp/a%3Fb%23c%25d.db?mode=ro")
      #expect(
        SQLiteAntigravityStore.readOnlyURI(for: url, immutable: true)
          == "file:/tmp/a%3Fb%23c%25d.db?mode=ro&immutable=1")
    }

    @Test func endToEndRowsBecomeRecords() throws {
      let scratch = try AIUsageScratch()
      let id = AIUsageProto.responseID(seconds: 1_798_024_966)
      try scratch.makeDatabase(
        "aaaa-1111", [AIUsageScratch.schema],
        blobs: [
          (0, AIUsageProto.row(responseID: id, uncached: 10, output: 20, cached: 30)), (1, [0xFF]),
        ])
      let source = AntigravityUsageSource(store: SQLiteAntigravityStore(root: scratch.root))
      let file = try #require(try source.discover(limits: .standard).first)
      let result = try source.read(file, limits: .standard)

      #expect(result.records.count == 1)
      #expect(result.skippedRecords == 1)
      #expect(result.records.first?.totalTokens == 60)
    }
  }
#endif
