#if os(macOS)
  import Foundation
  import NotchTestSupport
  import Testing

  @testable import PluginDownloadsActivity

  /// The real `DispatchSource` against a real folder: the only place where its handlers run on a
  /// background queue, which once trapped when they were built inside a main-actor method.
  @MainActor
  struct DispatchFolderWatchTests {
    private final class Changes {
      private(set) var received: [FolderChange] = []
      func record(_ change: FolderChange) { received.append(change) }
    }

    @Test func aNewFileIsReportedAndCancellingStopsTheEvents() async throws {
      let folder = try TemporaryFolder()
      let changes = Changes()
      let watch = try DispatchFolderWatch(url: folder.url) { changes.record($0) }

      try folder.file("a.zip.crdownload", "1")
      try await wait { changes.received.contains(.entries) }
      #expect(changes.received.contains(.entries))

      watch.cancel()
      watch.cancel()
      let count = changes.received.count
      try folder.file("b.zip.crdownload", "1")
      try await Task.sleep(for: .milliseconds(200))
      #expect(changes.received.count == count)
    }

    @Test func aFolderThatIsRemovedIsReportedAsUnavailable() async throws {
      let folder = try TemporaryFolder()
      let changes = Changes()
      let watch = try DispatchFolderWatch(url: folder.url) { changes.record($0) }
      try FileManager.default.removeItem(at: folder.url)
      try await wait { changes.received.contains(.folderUnavailable) }
      #expect(changes.received.contains(.folderUnavailable))
      watch.cancel()
    }

    @Test func aMissingFolderCannotBeWatched() throws {
      let folder = try TemporaryFolder()
      #expect(throws: DownloadsFolderError.missing) {
        try DispatchFolderWatch(url: folder.url.appending(path: "nope")) { _ in }
      }
    }
  }
#endif
