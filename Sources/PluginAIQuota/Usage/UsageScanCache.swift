import Foundation

/// What is kept of the files a scan has read: for each one, a fingerprint and its records. Records
/// hold counters, a model name, a time and hashed ids, never conversation content.
struct UsageScanCache: Codable, Equatable, Sendable {
  static let currentVersion = 1

  struct Entry: Codable, Equatable, Sendable {
    var fingerprint: UsageFileFingerprint
    var records: [UsageRecord]
    var skippedRecords: Int
  }

  var version = Self.currentVersion
  /// Source, then the hash of the file's key.
  var files: [String: [String: Entry]] = [:]

  init() {}

  /// A cache that is damaged or from another version is empty: it is rebuilt from the files.
  static func decode(_ data: Data) -> Self {
    guard let cache = try? JSONDecoder().decode(Self.self, from: data),
      cache.version == currentVersion
    else { return Self() }
    return cache
  }

  func encoded() -> Data? { try? JSONEncoder().encode(self) }

  func entries(of source: UsageSourceID) -> [String: Entry] { files[source.rawValue] ?? [:] }

  /// Every record of every source, in an order that does not depend on the run: a record that
  /// appears in two files is then always the same one that counts.
  var allRecords: [UsageRecord] {
    files.keys.sorted().flatMap { source in
      let entries = files[source] ?? [:]
      return entries.keys.sorted().flatMap { entries[$0]?.records ?? [] }
    }
  }

  var skippedRecords: Int {
    files.values.reduce(0) { $0 + $1.values.reduce(0) { $0 + $1.skippedRecords } }
  }

  mutating func removeAll(of source: UsageSourceID) { files[source.rawValue] = nil }

  /// Drops the records `isKept` rejects, for example those older than the retention. The files keep
  /// their fingerprints, so they are not read again.
  mutating func retainRecords(where isKept: (UsageRecord) -> Bool) {
    for (source, entries) in files {
      for (hash, entry) in entries where entry.records.contains(where: { !isKept($0) }) {
        files[source]?[hash]?.records = entry.records.filter(isKept)
      }
    }
  }
}

/// What one pass over a source did.
struct UsageScanOutcome: Equatable, Sendable {
  var discovered = 0
  var read = 0
  var unchanged = 0
  var dropped = 0
  /// Changed files this pass left for the next one.
  var pending = 0
  var failed = 0
  var skippedRecords = 0
  var truncatedFiles = 0
}

/// Brings the cache of one source up to date, reading only what changed.
enum UsageScanner {
  /// One capped pass.
  ///
  /// - A file whose fingerprint equals the cached one is not read.
  /// - A changed or new file is read, newest first, at most `maximumFilesPerCycle` per pass.
  /// - A file that is gone from the source is dropped from the cache.
  /// - A file that fails keeps its old entry. `failures` remembers it, with the fingerprint it
  ///   failed at, so that the caller's passes do not try it again until it changes: one broken
  ///   file cannot starve the others or keep the passes going. The caller clears `failures` when
  ///   the user asks for a new scan.
  static func scan(
    _ source: any UsageSource, cache: inout UsageScanCache, limits: UsageScanLimits,
    failures: inout [String: UsageFileFingerprint],
    isCancelled: () -> Bool = { Task.isCancelled }
  ) throws -> UsageScanOutcome {
    var outcome = UsageScanOutcome()
    let files = try source.discover(limits: limits)
    outcome.discovered = files.count
    var entries = cache.entries(of: source.id)

    var present: Set<String> = []
    var changed: [(file: UsageSourceFile, hash: String)] = []
    for file in files.prefix(limits.maximumFiles) {
      let hash = UsageHash.hex(file.key)
      present.insert(hash)
      if entries[hash]?.fingerprint == file.fingerprint {
        outcome.unchanged += 1
        failures[hash] = nil
      } else if failures[hash] == file.fingerprint {
        outcome.failed += 1
      } else {
        changed.append((file, hash))
      }
    }
    for hash in entries.keys where !present.contains(hash) {
      entries[hash] = nil
      outcome.dropped += 1
    }
    failures = failures.filter { present.contains($0.key) }

    changed.sort { $0.file.fingerprint.modified > $1.file.fingerprint.modified }
    for (index, item) in changed.enumerated() {
      if index >= limits.maximumFilesPerCycle || isCancelled() {
        outcome.pending = changed.count - index
        break
      }
      do {
        let result = try source.read(item.file, limits: limits)
        entries[item.hash] = UsageScanCache.Entry(
          fingerprint: item.file.fingerprint, records: result.records,
          skippedRecords: result.skippedRecords)
        outcome.read += 1
        failures[item.hash] = nil
        outcome.skippedRecords += result.skippedRecords
        if result.isTruncated { outcome.truncatedFiles += 1 }
      } catch {
        outcome.failed += 1
        failures[item.hash] = item.file.fingerprint
      }
    }
    cache.files[source.id.rawValue] = entries
    return outcome
  }

  /// Keeps the newest `limit` records of the cache. Whole files are never split: the oldest file
  /// that does not fit gives up its records but keeps its fingerprint, so it is not read again
  /// for as long as it does not change.
  /// A file is ranked by its newest record, but not by one dated after `now` plus a day: a single
  /// wrong date must not make a file the last one to be dropped.
  static func enforceRecordLimit(_ cache: inout UsageScanCache, limit: Int, now: Date) {
    var total = cache.allRecords.count
    guard total > limit else { return }
    var candidates: [(source: String, hash: String, newest: Int, count: Int)] = []
    for (source, entries) in cache.files {
      for (hash, entry) in entries where !entry.records.isEmpty {
        let ceiling = Int(now.timeIntervalSince1970) + 86_400
        let newest = min(entry.records.map(\.timestamp).max() ?? 0, ceiling)
        candidates.append((source, hash, newest, entry.records.count))
      }
    }
    let oldestFirst = candidates.sorted { ($0.newest, $0.hash) < ($1.newest, $1.hash) }
    for item in oldestFirst where total > limit {
      cache.files[item.source]?[item.hash]?.records = []
      total -= item.count
    }
  }
}
