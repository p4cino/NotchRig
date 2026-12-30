import Foundation

/// What a scan may read. A source that meets a limit stops there, and says so.
struct UsageScanLimits: Equatable, Sendable {
  /// A file larger than this is skipped, not read.
  var maximumFileBytes: Int64 = 512 * 1_048_576
  var maximumRecordsPerFile = 50_000
  var maximumBytesPerRecord = 8 * 1_048_576
  /// Changed files read in one cycle. The rest wait for the next cycle, so a first scan of a big
  /// history never holds the app for long.
  var maximumFilesPerCycle = 20
  var maximumFiles = 5_000
  /// Records kept across all files. Older ones go first.
  var maximumStoredRecords = 300_000

  static let standard = Self()
}

/// A file as the cache knows it: enough to see that it changed, nothing that identifies content.
struct UsageFileFingerprint: Codable, Hashable, Sendable {
  var size: Int64
  /// Milliseconds since 1970 of the last modification. Seconds would miss a second write in the
  /// same second as a scan.
  var modified: Int64
}

/// One file a source can read.
struct UsageSourceFile: Hashable, Sendable {
  /// Identifies the file within its source, such as the conversation id in its name. It is hashed
  /// before it is stored.
  let key: String
  let fingerprint: UsageFileFingerprint
}

/// What reading one file produced.
struct UsageParseResult: Equatable, Sendable {
  var records: [UsageRecord] = []
  /// Entries that could not be read: corrupt, too large, or without a usable number or time.
  var skippedRecords = 0
  /// The record limit stopped the read.
  var isTruncated = false
}

/// Why a source cannot be read at all.
enum UsageSourceError: Error, Equatable, Sendable {
  /// The tool has no data folder on this Mac. That is normal, not an error to show in red.
  case notInstalled
  case accessDenied
  /// A file could not be read, for example while another process was writing it.
  case unreadable
}

/// One kind of local log. A new tool is one adapter: list the files, read one into records.
///
/// Both methods block, and run off the main actor. Implementations are read-only, stay inside
/// their folder, and honour `UsageScanLimits`.
protocol UsageSource: Sendable {
  var id: UsageSourceID { get }

  /// The files that may hold usage, with their fingerprints. No file content is read.
  func discover(limits: UsageScanLimits) throws -> [UsageSourceFile]

  func read(_ file: UsageSourceFile, limits: UsageScanLimits) throws -> UsageParseResult
}
