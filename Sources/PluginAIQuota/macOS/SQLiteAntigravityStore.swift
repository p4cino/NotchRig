#if os(macOS)
  import Darwin
  import Foundation
  import SQLite3

  /// Reads Antigravity's conversation databases, read-only, and only `gen_metadata`.
  ///
  /// The databases belong to another app and are untrusted input:
  /// - Only regular files named `<id>.db` directly in the conversations folder are opened, never a
  ///   symbolic link, and the id is checked before it becomes a path.
  /// - The connection is read-only and has an authorizer that allows one `SELECT` of the `idx` and
  ///   `data` columns of `gen_metadata` and nothing else: no other table, no view, no trigger, no
  ///   function except `length`, no `PRAGMA`, no `ATTACH`.
  /// - Rows are streamed, so memory holds one blob at a time, and a progress handler stops a step
  ///   of the query that runs longer than `queryDeadline` seconds. The time that the caller
  ///   spends on a row is not counted.
  /// - `-wal` files are included in the fingerprint, because Antigravity writes to them first.
  /// - **Nothing is written in the folder, not even SQLite's own coordination file.** Without frames
  ///   in the `-wal` (absent or empty) the database is opened `immutable=1`: no sidecar, no lock.
  ///   With frames, `-wal` and the database are copied into a private `0700` folder, read there, and
  ///   the copy is deleted. A copy that changed while it was being made is thrown away. A sidecar
  ///   that is a link is refused. The `-shm` file of the other app is never opened.
  struct SQLiteAntigravityStore: AntigravityConversationStore {
    static let busyTimeoutMilliseconds: Int32 = 250
    static let snapshotPrefix = "NotchRigUsage-"
    static let staleSnapshotAge: TimeInterval = 3_600
    /// How many virtual machine steps pass between two looks at the deadline.
    static let progressInterval: Int32 = 100

    let root: URL
    let queryDeadline: TimeInterval
    /// The largest database or log that is copied for a snapshot.
    let maximumSnapshotBytes: Int64
    /// Where snapshot folders are made.
    let snapshotParent: URL

    init(
      root: URL = Self.defaultRoot(), queryDeadline: TimeInterval = 10,
      maximumSnapshotBytes: Int64 = 512 * 1_048_576,
      snapshotParent: URL = FileManager.default.temporaryDirectory
    ) {
      self.root = root
      self.queryDeadline = queryDeadline
      self.maximumSnapshotBytes = maximumSnapshotBytes
      self.snapshotParent = snapshotParent
    }

    static func defaultRoot() -> URL {
      FileManager.default.homeDirectoryForCurrentUser
        .appending(path: ".gemini", directoryHint: .isDirectory)
        .appending(path: "antigravity", directoryHint: .isDirectory)
        .appending(path: "conversations", directoryHint: .isDirectory)
    }

    /// A conversation id: letters, digits and hyphens, so it is a file name and never a path.
    static func isValidKey(_ key: String) -> Bool {
      (1...64).contains(key.utf8.count)
        && key.utf8.allSatisfy {
          (0x30...0x39).contains($0) || (0x41...0x5A).contains($0) || (0x61...0x7A).contains($0)
            || $0 == 0x2D
        }
    }

    // MARK: Files

    func conversations(limits: UsageScanLimits) throws -> [UsageSourceFile] {
      let manager = FileManager.default
      // The folder itself may be a link (dotfile setups do that); what is inside it may not.
      let folder = Self.resolved(root)
      var isDirectory: ObjCBool = false
      guard manager.fileExists(atPath: folder.path, isDirectory: &isDirectory),
        isDirectory.boolValue
      else { throw UsageSourceError.notInstalled }

      let keys: [URLResourceKey] = [
        .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey,
      ]
      let entries: [URL]
      do {
        entries = try manager.contentsOfDirectory(
          at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])
      } catch let error as CocoaError where error.code == .fileReadNoPermission {
        throw UsageSourceError.accessDenied
      } catch {
        throw UsageSourceError.unreadable
      }

      var files: [UsageSourceFile] = []
      for entry in entries where entry.pathExtension == "db" {
        let key = entry.deletingPathExtension().lastPathComponent
        guard Self.isValidKey(key), let main = Self.regularFileInfo(entry) else {
          continue
        }
        let wal = Self.regularFileInfo(
          folder.appending(path: key + ".db-wal", directoryHint: .notDirectory))
        files.append(
          UsageSourceFile(
            key: key,
            fingerprint: UsageFileFingerprint(
              size: main.size + (wal?.size ?? 0),
              modified: max(main.modified, wal?.modified ?? 0))))
      }
      // The newest first, so that the cap drops the oldest conversations and not an arbitrary few.
      files.sort { $0.fingerprint.modified > $1.fingerprint.modified }
      return Array(files.prefix(limits.maximumFiles))
    }

    /// `url` with every symbolic link in it resolved, so the path that is opened has none left and
    /// `SQLITE_OPEN_NOFOLLOW` can then refuse a link that appears in the last component.
    static func resolved(_ url: URL) -> URL {
      guard let pointer = realpath(url.path(percentEncoded: false), nil) else { return url }
      defer { free(pointer) }
      return URL(fileURLWithPath: String(cString: pointer), isDirectory: true)
    }

    private struct FileInfo: Equatable {
      var size: Int64
      var modified: Int64
    }

    /// Size and modification time of a regular file that is not a link, else `nil`.
    ///
    /// It is `lstat`, not `URL.resourceValues`: a `URL` caches what it was asked, so a second look
    /// at the same `URL` after the file changed would see the old values.
    private static func regularFileInfo(_ url: URL) -> FileInfo? {
      var info = stat()
      guard lstat(url.path(percentEncoded: false), &info) == 0,
        (info.st_mode & S_IFMT) == S_IFREG
      else { return nil }
      let milliseconds =
        Int64(info.st_mtimespec.tv_sec) * 1_000 + Int64(info.st_mtimespec.tv_nsec) / 1_000_000
      return FileInfo(size: Int64(info.st_size), modified: milliseconds)
    }

    // MARK: Rows

    func enumerateGenerationBlobs(
      of key: String, maximumRows: Int, maximumBytes: Int, _ body: ([UInt8]) -> Bool
    ) throws {
      guard Self.isValidKey(key), maximumRows > 0, maximumBytes > 0 else {
        throw UsageSourceError.unreadable
      }
      let url = Self.resolved(root).appending(path: key + ".db", directoryHint: .notDirectory)
      let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey]
      // Checked again here: the file may have been replaced since it was listed.
      guard let values = try? url.resourceValues(forKeys: Set(keys)),
        values.isSymbolicLink != true, values.isRegularFile == true
      else { throw UsageSourceError.unreadable }

      let folder = url.deletingLastPathComponent()
      let walURL = folder.appending(path: key + ".db-wal", directoryHint: .notDirectory)
      let main = Self.regularFileInfo(url)
      let wal = try Self.logInfo(walURL)
      let readInPlace = try readRows(
        key: key, url: url, walURL: walURL, wal: wal, maximumRows: maximumRows,
        maximumBytes: maximumBytes, body)
      // Read in place, the owner may have written and checkpointed in the middle of the read, which
      // can mix pages of two states. Then nothing of this read is kept: the caller sees an error
      // and tries the file again, and the fingerprint it holds is the older one.
      if readInPlace {
        guard Self.regularFileInfo(url) == main, try Self.logInfo(walURL) == wal else {
          throw UsageSourceError.unreadable
        }
      }
    }

    /// The size and time of the log, `nil` if there is none. A log that is not a regular file is an
    /// error: a link or a device is not what the other app writes.
    private static func logInfo(_ url: URL) throws -> FileInfo? {
      guard exists(url) else { return nil }
      guard let info = regularFileInfo(url) else { throw UsageSourceError.unreadable }
      return info
    }

    /// Returns whether the original file was read in place, as opposed to a copy of it.
    private func readRows(
      key: String, url: URL, walURL: URL, wal: FileInfo?, maximumRows: Int, maximumBytes: Int,
      _ body: ([UInt8]) -> Bool
    ) throws -> Bool {
      var target = url
      var isImmutable = true
      var snapshot: URL?
      defer { if let snapshot { try? FileManager.default.removeItem(at: snapshot) } }
      if let wal, wal.size > 0 {
        // Frames that are not in the database yet: a copy, so that SQLite can build its index
        // somewhere that is ours.
        let copy = try makeSnapshot(of: url, wal: walURL, key: key)
        snapshot = copy.directory
        target = copy.database
        isImmutable = false
      }

      var handle: OpaquePointer?
      let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOFOLLOW
      let code = sqlite3_open_v2(
        Self.readOnlyURI(for: target, immutable: isImmutable), &handle, flags, nil)
      defer { if let handle { sqlite3_close(handle) } }
      guard code == SQLITE_OK, let db = handle else {
        throw code == SQLITE_PERM || code == SQLITE_AUTH
          ? UsageSourceError.accessDenied : UsageSourceError.unreadable
      }
      sqlite3_busy_timeout(db, Self.busyTimeoutMilliseconds)
      sqlite3_exec(db, "PRAGMA query_only = ON", nil, nil, nil)
      // A file that shrinks under a memory map would raise SIGBUS in this process.
      sqlite3_exec(db, "PRAGMA mmap_size = 0", nil, nil, nil)
      // Nothing in the schema of a foreign file is trusted, and damaged cells are checked.
      sqlite3_exec(db, "PRAGMA trusted_schema = OFF", nil, nil, nil)
      sqlite3_exec(db, "PRAGMA cell_size_check = ON", nil, nil, nil)

      let deadline = Deadline(seconds: queryDeadline)
      let context = Unmanaged.passUnretained(deadline).toOpaque()
      sqlite3_progress_handler(
        db, Self.progressInterval,
        { pointer in
          guard let pointer else { return 0 }
          return Unmanaged<Deadline>.fromOpaque(pointer).takeUnretainedValue().hasPassed ? 1 : 0
        }, context)
      sqlite3_set_authorizer(db, Self.authorize, nil)
      defer {
        sqlite3_progress_handler(db, 0, nil, nil)
        withExtendedLifetime(deadline) {}
      }

      // Only a BLOB of at most the limit comes back. Anything else, such as a TEXT cell whose
      // `length` stops at a NUL byte, is NULL, which the parser counts as a skipped row.
      let sql = """
        SELECT idx, CASE WHEN typeof(data) = 'blob' AND length(data) <= ?1 THEN data END
        FROM gen_metadata ORDER BY idx LIMIT ?2
        """
      var statement: OpaquePointer?
      let prepared = sqlite3_prepare_v2(db, sql, -1, &statement, nil)
      // No such table, or a table or view the authorizer refused: there is simply nothing to read.
      // Any other error, such as a column that was renamed, is the file being unreadable.
      // A file that is not a database, or is corrupt or locked, is unreadable and is tried again.
      if prepared == SQLITE_AUTH { return isImmutable }
      if prepared == SQLITE_ERROR, String(cString: sqlite3_errmsg(db)).hasPrefix("no such table") {
        return isImmutable
      }
      guard prepared == SQLITE_OK, let statement else { throw UsageSourceError.unreadable }
      defer { sqlite3_finalize(statement) }
      sqlite3_bind_int64(statement, 1, Int64(maximumBytes))
      sqlite3_bind_int64(statement, 2, Int64(maximumRows))

      while true {
        deadline.restart()
        let step = sqlite3_step(statement)
        if step == SQLITE_DONE { return isImmutable }
        guard step == SQLITE_ROW else {
          // Busy, interrupted by the deadline, or corrupt: the file is tried again next time.
          throw UsageSourceError.unreadable
        }
        var bytes: [UInt8] = []
        if sqlite3_column_type(statement, 1) == SQLITE_BLOB {
          let count = Int(sqlite3_column_bytes(statement, 1))
          if count > 0, count <= maximumBytes, let pointer = sqlite3_column_blob(statement, 1) {
            bytes = Array(UnsafeRawBufferPointer(start: pointer, count: count))
          }
        }
        if !body(bytes) { return isImmutable }
      }
    }

    /// One `SELECT` of `gen_metadata`.`idx` and `.data` that may call `length` and `typeof`, and
    /// nothing else.
    private static let authorize:
      @convention(c) (
        UnsafeMutableRawPointer?, Int32, UnsafePointer<CChar>?, UnsafePointer<CChar>?,
        UnsafePointer<CChar>?, UnsafePointer<CChar>?
      ) -> Int32 = { _, action, first, second, _, _ in
        switch action {
        case SQLITE_SELECT:
          return SQLITE_OK
        case SQLITE_READ:
          guard let first, let second, String(cString: first) == "gen_metadata" else {
            return SQLITE_DENY
          }
          let column = String(cString: second)
          return column == "idx" || column == "data" ? SQLITE_OK : SQLITE_DENY
        case SQLITE_FUNCTION:
          guard let second else { return SQLITE_DENY }
          let name = String(cString: second).lowercased()
          return name == "length" || name == "typeof" ? SQLITE_OK : SQLITE_DENY
        default:
          return SQLITE_DENY
        }
      }

    // MARK: Snapshot

    /// The database and its log copied into a new `0700` folder. Both are read with `O_NOFOLLOW`,
    /// from a regular file only, at most `maximumSnapshotBytes` each. If either changed while it
    /// was copied the copy may be torn, so it is discarded and the file is tried again later.
    private func makeSnapshot(
      of database: URL, wal: URL, key: String
    ) throws -> (directory: URL, database: URL) {
      guard let before = Self.regularFileInfo(database),
        let walBefore = Self.regularFileInfo(wal),
        before.size <= maximumSnapshotBytes, walBefore.size <= maximumSnapshotBytes
      else { throw UsageSourceError.unreadable }

      removeStaleSnapshots()
      let directory = Self.resolved(snapshotParent).appending(
        path: Self.snapshotPrefix + UUID().uuidString, directoryHint: .isDirectory)
      do {
        try FileManager.default.createDirectory(
          at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
      } catch {
        throw UsageSourceError.unreadable
      }
      let copy = directory.appending(path: key + ".db", directoryHint: .notDirectory)
      do {
        // Either order could tear if the other app writes in between, which the check below
        // after the copy catches.
        try Self.copyBounded(
          from: wal, to: directory.appending(path: key + ".db-wal", directoryHint: .notDirectory),
          maximumBytes: maximumSnapshotBytes)
        try Self.copyBounded(from: database, to: copy, maximumBytes: maximumSnapshotBytes)
      } catch {
        try? FileManager.default.removeItem(at: directory)
        throw UsageSourceError.unreadable
      }
      guard let after = Self.regularFileInfo(database),
        let walAfter = Self.regularFileInfo(wal),
        after == before, walAfter == walBefore
      else {
        try? FileManager.default.removeItem(at: directory)
        throw UsageSourceError.unreadable
      }
      return (directory, copy)
    }

    /// Folders that an earlier run left behind, for example after it was killed. They hold a copy of
    /// conversation data, so they do not stay: anything of this kind older than an hour goes.
    private func removeStaleSnapshots() {
      let keys: [URLResourceKey] = [
        .isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey,
      ]
      guard
        let entries = try? FileManager.default.contentsOfDirectory(
          at: Self.resolved(snapshotParent), includingPropertiesForKeys: keys)
      else { return }
      for entry in entries where entry.lastPathComponent.hasPrefix(Self.snapshotPrefix) {
        guard let values = try? entry.resourceValues(forKeys: Set(keys)),
          values.isSymbolicLink != true, values.isDirectory == true,
          let modified = values.contentModificationDate,
          Date().timeIntervalSince(modified) > Self.staleSnapshotAge
        else { continue }
        try? FileManager.default.removeItem(at: entry)
      }
    }

    private static func copyBounded(from source: URL, to destination: URL, maximumBytes: Int64)
      throws
    {
      let input = open(source.path(percentEncoded: false), O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
      guard input >= 0 else { throw UsageSourceError.unreadable }
      let reader = FileHandle(fileDescriptor: input, closeOnDealloc: true)
      var info = stat()
      guard fstat(input, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
        throw UsageSourceError.unreadable
      }
      let output = open(
        destination.path(percentEncoded: false), O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
      guard output >= 0 else { throw UsageSourceError.unreadable }
      let writer = FileHandle(fileDescriptor: output, closeOnDealloc: true)
      var total: Int64 = 0
      while let chunk = try reader.read(upToCount: 1_048_576), !chunk.isEmpty {
        total += Int64(chunk.count)
        guard total <= maximumBytes else { throw UsageSourceError.unreadable }
        try writer.write(contentsOf: chunk)
      }
      try writer.close()
    }

    /// Whether anything, of any type, is at `url`. A link is not followed.
    private static func exists(_ url: URL) -> Bool {
      var info = stat()
      return lstat(url.path(percentEncoded: false), &info) == 0
    }

    /// A `file:` URI with the path percent-encoded, so a `?` or `#` in it cannot add options.
    static func readOnlyURI(for url: URL, immutable: Bool = false) -> String {
      var allowed = CharacterSet.urlPathAllowed
      allowed.remove(charactersIn: "?#&;%")
      let raw = url.path(percentEncoded: false)
      let encoded = raw.addingPercentEncoding(withAllowedCharacters: allowed) ?? raw
      return "file:\(encoded)?mode=ro" + (immutable ? "&immutable=1" : "")
    }

    /// Read from the progress handler's thread, which is the one running the query. It uses the
    /// monotonic clock, so a change of the wall clock cannot cut a query short.
    private final class Deadline {
      private let limit: Duration
      private var end: ContinuousClock.Instant

      init(seconds: TimeInterval) {
        limit = .seconds(seconds)
        end = .now + limit
      }

      func restart() { end = .now + limit }
      var hasPassed: Bool { .now >= end }
    }
  }
#endif
