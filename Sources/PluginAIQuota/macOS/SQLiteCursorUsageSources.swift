#if os(macOS)
  import Foundation
  import SQLite3

  private enum CursorSQLite {
    /// Builds a read-only `file:` URI **without** `immutable=1`, so uncheckpointed WAL frames stay
    /// visible when the database is actively written by another process.
    static func readOnlyURI(for url: URL) -> String {
      var allowed = CharacterSet.urlPathAllowed
      allowed.remove(charactersIn: "?#&;")
      let raw = url.path(percentEncoded: false)
      let encoded = raw.addingPercentEncoding(withAllowedCharacters: allowed) ?? raw
      return "file:\(encoded)?mode=ro"
    }

    static func openReadOnly(at url: URL) -> (db: OpaquePointer?, code: Int32) {
      var db: OpaquePointer?
      let code = sqlite3_open_v2(
        readOnlyURI(for: url), &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil)
      if code == SQLITE_OK, let db {
        sqlite3_busy_timeout(db, CursorLimits.busyTimeoutMilliseconds)
      }
      return (db, code)
    }

    static func stringColumn(_ statement: OpaquePointer, index: Int32) -> String? {
      guard sqlite3_column_type(statement, index) != SQLITE_NULL,
        let pointer = sqlite3_column_text(statement, index)
      else { return nil }
      let byteCount = Int(sqlite3_column_bytes(statement, index))
      guard byteCount >= 0 else { return nil }
      let bytes = UnsafeBufferPointer(start: pointer, count: byteCount)
      return String(decoding: bytes, as: UTF8.self)
    }
  }

  /// Reads `@cursor/sdk` token records from `<projects>/<project>/sdk-agent-store/<store>/index.db`.
  ///
  /// Only the `runs` table is queried; `agents` is never touched because `agents.metadata_json`
  /// holds blob encryption keys.
  struct SQLiteCursorSDKUsageSource: CursorSDKUsageSource {
    func runs(in directory: String, since: Date) async throws -> [CursorSDKRunRecord] {
      let manager = FileManager.default
      let root = URL(fileURLWithPath: directory, isDirectory: true).resolvingSymlinksInPath()
      let home = manager.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path
      guard root.path != "/", root.path != home else {
        throw QuotaError.notConfigured("the Cursor projects folder (not your home folder)")
      }
      var isDirectory: ObjCBool = false
      guard manager.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue
      else {
        throw QuotaError.noData("The Cursor projects folder does not exist.")
      }

      let databases = try discoverDatabases(under: root)
      guard !databases.isEmpty else {
        throw QuotaError.noData("No @cursor/sdk run stores found in that folder.")
      }

      // One-day cushion avoids dropping boundary rows caused by timezone offsets or fractional
      // seconds; exact UTC month filtering happens in `CursorSDKUsageParser`.
      let formatter = ISO8601DateFormatter()
      formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
      let sinceCutoff = formatter.string(from: since.addingTimeInterval(-86_400))

      var records: [CursorSDKRunRecord] = []
      for databaseURL in databases {
        try Task.checkCancellation()
        let remaining = CursorLimits.maximumRuns - records.count
        guard remaining > 0 else { break }
        records.append(
          contentsOf: readRuns(from: databaseURL, sinceCutoff: sinceCutoff, limit: remaining))
      }
      return records
    }

    private func discoverDatabases(under root: URL) throws -> [URL] {
      let manager = FileManager.default
      let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey]
      let projectEntries: [URL]
      do {
        projectEntries = try manager.contentsOfDirectory(
          at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])
      } catch let error as CocoaError where error.code == .fileReadNoPermission {
        throw QuotaError.accessDenied
      } catch {
        throw QuotaError.noData("The Cursor projects folder could not be read.")
      }

      var databases: [URL] = []
      for project in projectEntries {
        try Task.checkCancellation()
        guard databases.count < CursorLimits.maximumDatabases else { break }
        guard let projectValues = try? project.resourceValues(forKeys: Set(keys)),
          projectValues.isSymbolicLink != true, projectValues.isDirectory == true
        else { continue }

        let storeRoot = project.appending(path: "sdk-agent-store", directoryHint: .isDirectory)
        guard let storeRootValues = try? storeRoot.resourceValues(forKeys: Set(keys)),
          storeRootValues.isSymbolicLink != true, storeRootValues.isDirectory == true,
          let stores = try? manager.contentsOfDirectory(
            at: storeRoot, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])
        else { continue }

        for store in stores {
          guard databases.count < CursorLimits.maximumDatabases else { break }
          guard let storeValues = try? store.resourceValues(forKeys: Set(keys)),
            storeValues.isSymbolicLink != true, storeValues.isDirectory == true
          else { continue }
          let dbURL = store.appending(path: "index.db", directoryHint: .notDirectory)
          guard let dbValues = try? dbURL.resourceValues(forKeys: Set(keys)),
            dbValues.isSymbolicLink != true, dbValues.isRegularFile == true
          else { continue }
          databases.append(dbURL)
        }
      }
      return databases
    }

    private func readRuns(from url: URL, sinceCutoff: String, limit: Int) -> [CursorSDKRunRecord] {
      let (db, openCode) = CursorSQLite.openReadOnly(at: url)
      defer {
        if let db { sqlite3_close(db) }
      }
      guard openCode == SQLITE_OK, let db else { return [] }

      let sql = """
        SELECT run_id, model, created_at, finished_at, usage_json
        FROM runs
        WHERE usage_json IS NOT NULL AND usage_json != '' AND created_at >= ?
        LIMIT ?
        """
      var statement: OpaquePointer?
      guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
        return []
      }
      defer { sqlite3_finalize(statement) }

      return sinceCutoff.withCString { cutoffPointer in
        guard sqlite3_bind_text(statement, 1, cutoffPointer, -1, nil) == SQLITE_OK,
          sqlite3_bind_int64(statement, 2, Int64(limit)) == SQLITE_OK
        else { return [] }

        var rows: [CursorSDKRunRecord] = []
        while sqlite3_step(statement) == SQLITE_ROW {
          guard let runID = CursorSQLite.stringColumn(statement, index: 0),
            let createdText = CursorSQLite.stringColumn(statement, index: 2),
            let createdAt = CursorDateParser.parseISO8601(createdText),
            let usageJSON = CursorSQLite.stringColumn(statement, index: 4),
            !usageJSON.isEmpty,
            usageJSON.utf8.count <= CursorLimits.maximumUsageJSONBytes
          else { continue }
          let model = CursorSQLite.stringColumn(statement, index: 1)
          let finishedAt = CursorDateParser.parseISO8601(
            CursorSQLite.stringColumn(statement, index: 3))
          rows.append(
            CursorSDKRunRecord(
              runID: runID, model: model, createdAt: createdAt, finishedAt: finishedAt,
              usageJSON: usageJSON))
        }
        return rows
      }
    }
  }

  /// Reads only `aiSettings.enterprisePlanUsageSnapshot` from `state.vscdb`.
  struct SQLiteCursorUsageSnapshotSource: CursorUsageSnapshotSource {
    let homeDirectory: URL

    init(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) {
      self.homeDirectory = homeDirectory
    }

    static func detectStateDatabase(
      homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> String? {
      let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey]
      for candidate in CursorPaths.stateDatabaseCandidates(
        homeDirectory: homeDirectory.path(percentEncoded: false))
      {
        let url = URL(fileURLWithPath: candidate, isDirectory: false)
        guard let values = try? url.resourceValues(forKeys: keys),
          values.isSymbolicLink != true, values.isRegularFile == true
        else { continue }
        return candidate
      }
      return nil
    }

    func snapshotJSON(at path: String) async throws -> Data {
      try Task.checkCancellation()
      let resolvedPath: String
      if path.isEmpty {
        guard let detected = Self.detectStateDatabase(homeDirectory: homeDirectory) else {
          throw QuotaError.noData(
            "Could not find state.vscdb automatically. Choose it in Settings.")
        }
        resolvedPath = detected
      } else {
        resolvedPath = path
      }
      let url = URL(fileURLWithPath: resolvedPath, isDirectory: false)
      let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey]
      do {
        let values = try url.resourceValues(forKeys: keys)
        guard values.isSymbolicLink != true, values.isRegularFile == true else {
          throw QuotaError.noData("The state.vscdb file could not be read.")
        }
      } catch let error as CocoaError where error.code == .fileReadNoPermission {
        throw QuotaError.accessDenied
      } catch let error as QuotaError {
        throw error
      } catch {
        throw QuotaError.noData("The state.vscdb file does not exist.")
      }

      let (db, openCode) = CursorSQLite.openReadOnly(at: url)
      defer {
        if let db { sqlite3_close(db) }
      }
      if openCode == SQLITE_AUTH || openCode == SQLITE_PERM || openCode == SQLITE_READONLY {
        throw QuotaError.accessDenied
      }
      guard openCode == SQLITE_OK, let db else {
        throw QuotaError.noData("The state.vscdb file could not be opened.")
      }

      let sql = "SELECT value FROM ItemTable WHERE key = ? LIMIT 1"
      var statement: OpaquePointer?
      guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
        throw QuotaError.noData("No usage snapshot found in state.vscdb.")
      }
      defer { sqlite3_finalize(statement) }

      return try CursorLimits.snapshotKey.withCString { keyPointer in
        guard sqlite3_bind_text(statement, 1, keyPointer, -1, nil) == SQLITE_OK else {
          throw QuotaError.noData("No usage snapshot found in state.vscdb.")
        }
        let stepCode = sqlite3_step(statement)
        guard stepCode == SQLITE_ROW else {
          if stepCode == SQLITE_AUTH || stepCode == SQLITE_PERM {
            throw QuotaError.accessDenied
          }
          throw QuotaError.noData("No usage snapshot found in state.vscdb.")
        }
        let byteCount = Int(sqlite3_column_bytes(statement, 0))
        guard byteCount > 0 else {
          throw QuotaError.noData("The cached usage snapshot is empty.")
        }
        guard byteCount <= CursorLimits.maximumSnapshotBytes else {
          throw QuotaError.responseTooLarge
        }

        switch sqlite3_column_type(statement, 0) {
        case SQLITE_TEXT:
          guard let pointer = sqlite3_column_text(statement, 0) else {
            throw QuotaError.noData("The cached usage snapshot is empty.")
          }
          return Data(bytes: pointer, count: byteCount)
        case SQLITE_BLOB:
          guard let pointer = sqlite3_column_blob(statement, 0) else {
            throw QuotaError.noData("The cached usage snapshot is empty.")
          }
          return Data(bytes: pointer, count: byteCount)
        default:
          throw QuotaError.unreadableResponse
        }
      }
    }
  }
#endif
