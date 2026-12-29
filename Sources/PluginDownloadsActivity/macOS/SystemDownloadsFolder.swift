#if os(macOS)
  import Dispatch
  import Foundation

  /// The user's real Downloads folder.
  ///
  /// Nothing here runs before `requestAccess()`: constructing it only resolves a path. Reads happen
  /// off the main actor, so a macOS privacy prompt (which blocks the calling thread until the user
  /// answers) never freezes the notch.
  @MainActor
  final class SystemDownloadsFolder: DownloadsFolder {
    private let reader: DiskDownloadsReader

    init() {
      reader = DiskDownloadsReader(url: DiskDownloadsReader.downloadsFolder())
    }

    func requestAccess() async -> DownloadsFolderStatus {
      let reader = reader
      return await Task.detached(priority: .userInitiated) { reader.requestAccess() }.value
    }

    func watch(_ onChange: @escaping @MainActor (FolderChange) -> Void) throws -> any FolderWatch {
      try DispatchFolderWatch(url: reader.url, onChange: onChange)
    }

    func read(only names: [String]?) async throws -> [FolderEntry] {
      let reader = reader
      // Not `Task.detached`: a detached task does not inherit cancellation, so a slow walk of a
      // network-mounted Downloads folder outlived `stop()` and kept the plugin busy after disable.
      return try await Task(priority: .utility) {
        try Task.checkCancellation()
        let entries = try reader.read(only: names)
        try Task.checkCancellation()
        return entries
      }.value
    }

    func exists(_ name: String) -> Bool {
      reader.exists(name)
    }

    func url(for name: String) -> URL {
      reader.url.appending(path: name)
    }
  }

  /// Watches a folder's entries with a `DispatchSource`. It reports additions, removals and
  /// renames, not a file that only grows.
  @MainActor
  final class DispatchFolderWatch: FolderWatch {
    private var source: (any DispatchSourceFileSystemObject)?
    private var onChange: (@MainActor (FolderChange) -> Void)?

    init(url: URL, onChange: @escaping @MainActor (FolderChange) -> Void) throws {
      let descriptor = open(url.path(percentEncoded: false), O_EVTONLY)
      guard descriptor >= 0 else {
        throw DiskDownloadsReader.classify(POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO))
      }
      self.onChange = onChange
      source = Self.makeSource(descriptor: descriptor) { [weak self] change in
        Task { @MainActor [weak self] in
          self?.onChange?(change)
        }
      }
    }

    /// Built outside the main actor on purpose: the handlers run on a background queue, and a
    /// closure written inside a main-actor method would be checked against the main executor and
    /// trap on its first call.
    private nonisolated static func makeSource(
      descriptor: Int32, deliver: @escaping @Sendable (FolderChange) -> Void
    ) -> any DispatchSourceFileSystemObject {
      let source = DispatchSource.makeFileSystemObjectSource(
        fileDescriptor: descriptor,
        eventMask: [.write, .extend, .delete, .rename, .revoke],
        queue: .global(qos: .utility)
      )
      source.setEventHandler { [weak source] in
        guard let flags = source?.data else { return }
        let isGone = !flags.isDisjoint(with: [.delete, .rename, .revoke])
        deliver(isGone ? .folderUnavailable : .entries)
      }
      // The descriptor is closed here and nowhere else, once the source is fully cancelled.
      source.setCancelHandler { close(descriptor) }
      source.resume()
      return source
    }

    func cancel() {
      onChange = nil
      source?.cancel()
      source = nil
    }
  }
#endif
