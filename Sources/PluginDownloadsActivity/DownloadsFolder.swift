import Foundation

/// One item of the Downloads folder as the plugin needs it. Never holds file contents.
struct FolderEntry: Hashable, Sendable {
  var name: String
  var isDirectory = false
  /// Bytes on disk. For a Safari `.download` bundle: the bytes received so far.
  var size: Int64?
  var modified: Date?
  /// Safari only: the size the finished file will have, from the bundle's `Info.plist`.
  var expectedSize: Int64?

  init(
    name: String, isDirectory: Bool = false, size: Int64? = nil, modified: Date? = nil,
    expectedSize: Int64? = nil
  ) {
    self.name = name
    self.isDirectory = isDirectory
    self.size = size
    self.modified = modified
    self.expectedSize = expectedSize
  }
}

enum DownloadsFolderError: Error, Hashable, Sendable {
  /// macOS refuses access to the folder (privacy settings).
  case accessDenied
  /// The folder does not exist any more.
  case missing
  /// Anything else. Treated as temporary.
  case failed
}

/// The outcome of the first access to the folder.
enum DownloadsFolderStatus: Hashable, Sendable {
  case granted
  case denied
  case missing
}

/// What a folder watch reports.
enum FolderChange: Hashable, Sendable {
  /// Entries were added, removed or renamed. A file that only grows reports nothing.
  case entries
  /// The folder itself was deleted, renamed or unmounted.
  case folderUnavailable
}

/// A subscription to a folder. `cancel()` is synchronous and idempotent, and nothing is delivered
/// after it returns.
@MainActor
protocol FolderWatch: AnyObject {
  func cancel()
}

/// The user's Downloads folder: the real one in the app, a fake in tests.
///
/// Nothing here may be called before the user pressed Connect, except by `requestAccess()`.
@MainActor
protocol DownloadsFolder: AnyObject {
  /// The first access to the folder, the one that makes macOS show its prompt. It must not block
  /// the main actor while the prompt is open. Call it only through
  /// `PluginContext.requestAccess(to:using:)`.
  func requestAccess() async -> DownloadsFolderStatus

  /// Starts watching. `onChange` runs on the main actor. Call it only after access was granted.
  func watch(_ onChange: @escaping @MainActor (FolderChange) -> Void) throws -> any FolderWatch

  /// The entries of the folder, or only the named ones (those that still exist). Throws
  /// `DownloadsFolderError`. An entry that disappears while it is being read is left out.
  func read(only names: [String]?) async throws -> [FolderEntry]

  func exists(_ name: String) -> Bool
  func url(for name: String) -> URL
}

/// Time as the model sees it, replaceable in tests.
struct DownloadsClock: Sendable {
  var now: @MainActor @Sendable () -> Date
  /// Throws `CancellationError` when the surrounding task is cancelled.
  var sleep: @MainActor @Sendable (TimeInterval) async throws -> Void

  static let system = Self(
    now: { Date() },
    sleep: { try await Task.sleep(for: .seconds($0), clock: .continuous) }
  )
}
