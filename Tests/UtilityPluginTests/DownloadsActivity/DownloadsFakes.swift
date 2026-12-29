import Foundation
import NotchTestSupport

@testable import PluginDownloadsActivity

/// A scripted Downloads folder. It delivers events even after `cancel()`, so that tests prove it is
/// the model, not the fake, that drops late events.
@MainActor
final class FakeDownloadsFolder: DownloadsFolder {
  @MainActor
  final class Watch: FolderWatch {
    let onChange: @MainActor (FolderChange) -> Void
    private(set) var cancelCount = 0
    var isCancelled: Bool { cancelCount > 0 }

    init(onChange: @escaping @MainActor (FolderChange) -> Void) {
      self.onChange = onChange
    }

    func cancel() {
      cancelCount += 1
    }
  }

  private let clock: TestClock
  private var items: [String: FolderEntry] = [:]
  private var gate: [CheckedContinuation<Void, Never>] = []

  /// What `requestAccess()` answers.
  var requestStatus: DownloadsFolderStatus = .granted
  var watchError: DownloadsFolderError?
  /// Thrown by every read while set.
  var readError: DownloadsFolderError?
  /// While `true`, reads wait until `releaseReads()`.
  var holdsReads = false

  private(set) var requestCount = 0
  private(set) var watchCount = 0
  private(set) var fullReadCount = 0
  private(set) var sizeReadCount = 0
  private(set) var existsCount = 0
  private(set) var urlCount = 0
  private(set) var watches: [Watch] = []

  init(clock: TestClock) {
    self.clock = clock
  }

  var liveWatches: Int { watches.filter { !$0.isCancelled }.count }
  var readCount: Int { fullReadCount + sizeReadCount }
  /// Every call that touches the folder, which must stay zero before the user pressed Connect.
  var touchCount: Int {
    requestCount + watchCount + fullReadCount + sizeReadCount + existsCount + urlCount
  }

  // MARK: The disk, as a browser changes it

  func put(
    _ name: String, size: Int64 = 0, expected: Int64? = nil, directory: Bool = false,
    modified: Date? = nil
  ) {
    items[name] = FolderEntry(
      name: name, isDirectory: directory, size: size, modified: modified ?? clock.now,
      expectedSize: expected)
  }

  /// Grows a file, as a browser writing to it does. Raises no event.
  func grow(_ name: String, to size: Int64) {
    items[name]?.size = size
    items[name]?.modified = clock.now
  }

  func remove(_ name: String) {
    items[name] = nil
  }

  func rename(_ name: String, to newName: String) {
    guard var entry = items.removeValue(forKey: name) else { return }
    entry.name = newName
    items[newName] = entry
  }

  func has(_ name: String) -> Bool { items[name] != nil }

  /// Tells every watch ever made, cancelled or not.
  func emit(_ change: FolderChange = .entries) {
    for watch in watches {
      watch.onChange(change)
    }
  }

  func releaseReads() {
    holdsReads = false
    let waiting = gate
    gate = []
    for continuation in waiting {
      continuation.resume()
    }
  }

  // MARK: DownloadsFolder

  func requestAccess() async -> DownloadsFolderStatus {
    requestCount += 1
    return requestStatus
  }

  func watch(_ onChange: @escaping @MainActor (FolderChange) -> Void) throws -> any FolderWatch {
    watchCount += 1
    if let watchError { throw watchError }
    let watch = Watch(onChange: onChange)
    watches.append(watch)
    return watch
  }

  func read(only names: [String]?) async throws -> [FolderEntry] {
    if names == nil { fullReadCount += 1 } else { sizeReadCount += 1 }
    if holdsReads {
      await withCheckedContinuation { gate.append($0) }
    }
    if let readError { throw readError }
    guard let names else { return Array(items.values) }
    return names.compactMap { items[$0] }
  }

  func exists(_ name: String) -> Bool {
    existsCount += 1
    return items[name] != nil
  }

  func url(for name: String) -> URL {
    urlCount += 1
    return URL(filePath: "/Downloads").appending(path: name)
  }
}
