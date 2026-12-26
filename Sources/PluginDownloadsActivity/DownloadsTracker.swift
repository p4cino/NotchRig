import Foundation

/// What a finished-looking file looked like, so that a file that was already there is not mistaken
/// for the result of a download. Firefox, for one, creates an empty file under the final name.
struct FileFingerprint: Hashable, Sendable {
  let size: Int64?
  let modified: Date?

  init(_ entry: FolderEntry) {
    size = entry.size
    modified = entry.modified
  }
}

/// A download in progress, as far as the folder shows it.
struct TrackedDownload: Hashable, Sendable, Identifiable {
  let id: Int
  var partialName: String
  var name: PartialName
  var received: Int64
  /// Known only where the browser exposes it (Safari). Never estimated.
  var expected: Int64?
  var lastGrowth: Date
  /// The finals that matched this download's name when it was first seen.
  var baseline: [String: FileFingerprint]
  /// No growth for a long time (a paused download). It is not published and not polled.
  var isDormant = false
  /// How many full scans in a row found the partial gone without a matching final.
  var missedScans = 0

  var isPending: Bool { missedScans > 0 }

  /// `nil` while the total is unknown.
  var fraction: Double? {
    guard let expected, expected > 0 else { return nil }
    return min(max(Double(received) / Double(expected), 0), 1)
  }

  /// Chrome's temporary name says nothing the user would recognize.
  var title: String { name.isOpaque ? "Downloading" : name.stem }
}

enum TrackerEvent: Hashable, Sendable {
  /// `size` is `nil` for a folder.
  case finished(id: Int, name: String, size: Int64?)
  /// The partial file vanished and no finished file took its place.
  case cancelled(id: Int)
}

/// What the next tick has to read.
enum TickPlan: Hashable, Sendable {
  case nothing
  /// The sizes of these partial files.
  case sizes([String])
  /// A download may have finished: look at the whole folder.
  case fullScan
}

/// Turns what the folder shows into downloads. Plain values in, plain values out: it knows no clock
/// but the `now` it is given, and does no I/O.
struct DownloadsTracker: Sendable {
  /// A partial file that was already there is adopted only if it changed this recently.
  static let adoptionWindow: TimeInterval = 60
  /// A download that has not grown for this long is dormant.
  static let stallTimeout: TimeInterval = 120
  /// A download is cancelled when its partial is gone and unmatched in this many full scans. The
  /// extra scan covers a listing that catches a rename half way.
  static let graceScans = 2

  private(set) var downloads: [TrackedDownload] = []
  private var previousNames: Set<String>?
  private var nextID = 1

  /// The downloads worth showing.
  var visible: [TrackedDownload] { downloads.filter { !$0.isDormant } }

  /// True while something needs the once-per-second look.
  var needsTick: Bool { downloads.contains { $0.isPending || !$0.isDormant } }

  var tickPlan: TickPlan {
    if downloads.contains(where: \.isPending) { return .fullScan }
    let names = downloads.filter { !$0.isDormant }.map(\.partialName)
    return names.isEmpty ? .nothing : .sizes(names)
  }

  // MARK: Full scan

  mutating func apply(_ entries: [FolderEntry], now: Date) -> [TrackerEvent] {
    let listed = entries.filter { !$0.name.hasPrefix(".") }
    let names = Set(listed.map(\.name))
    let isFirstScan = previousNames == nil
    let previous = previousNames ?? []
    previousNames = names

    var partials: [String: (name: PartialName, entry: FolderEntry)] = [:]
    var finals: [FolderEntry] = []
    for entry in listed {
      // Safari's partial is always a bundle; a plain file called `x.download` is not a download.
      if let name = PartialName(fileName: entry.name), name.kind != .safari || entry.isDirectory {
        partials[entry.name] = (name, entry)
      } else {
        finals.append(entry)
      }
    }

    continueRenamedPartial(
      partials: partials, finals: finals, previous: previous, isFirstScan: isFirstScan)
    for index in downloads.indices {
      guard let present = partials[downloads[index].partialName] else { continue }
      downloads[index].missedScans = 0
      update(&downloads[index], from: present.entry, now: now)
    }
    adoptNewPartials(
      partials: partials, finals: finals, previous: previous, isFirstScan: isFirstScan, now: now)
    return resolveVanished(
      partials: partials, finals: finals, previous: previous, isFirstScan: isFirstScan)
  }

  /// Chrome renames `Unconfirmed N.crdownload` to `<name>.crdownload` once it knows the name. That
  /// is the same download, not a cancel and a new one.
  private mutating func continueRenamedPartial(
    partials: [String: (name: PartialName, entry: FolderEntry)],
    finals: [FolderEntry], previous: Set<String>, isFirstScan: Bool
  ) {
    guard !isFirstScan else { return }
    let trackedNames = Set(downloads.map(\.partialName))
    let vanished = downloads.indices.filter {
      downloads[$0].name.isOpaque && partials[downloads[$0].partialName] == nil
    }
    let arrived = partials.values.filter {
      $0.name.kind == .chromium && !$0.name.isOpaque && !trackedNames.contains($0.entry.name)
        && !previous.contains($0.entry.name)
    }
    guard vanished.count == 1, arrived.count == 1, let index = vanished.first,
      let successor = arrived.first,
      (successor.entry.size ?? 0) >= downloads[index].received
    else { return }
    downloads[index].partialName = successor.entry.name
    downloads[index].name = successor.name
    // An opaque name had no baseline; now that the name is known, files that are already there
    // must not be mistaken for its result.
    downloads[index].baseline = Self.baseline(for: successor.name, in: finals)
  }

  private mutating func adoptNewPartials(
    partials: [String: (name: PartialName, entry: FolderEntry)],
    finals: [FolderEntry], previous: Set<String>, isFirstScan: Bool, now: Date
  ) {
    let trackedNames = Set(downloads.map(\.partialName))
    for key in partials.keys.sorted() where !trackedNames.contains(key) {
      guard let (name, entry) = partials[key] else { continue }
      let isNew = !isFirstScan && !previous.contains(key)
      let isRecent = entry.modified.map { now.timeIntervalSince($0) <= Self.adoptionWindow } ?? true
      guard isNew || isRecent else { continue }
      let baseline = Self.baseline(for: name, in: finals)
      downloads.append(
        TrackedDownload(
          id: nextID, partialName: key, name: name, received: entry.size ?? 0,
          expected: Self.expectedSize(of: entry), lastGrowth: now, baseline: baseline))
      nextID += 1
    }
  }

  private mutating func resolveVanished(
    partials: [String: (name: PartialName, entry: FolderEntry)],
    finals: [FolderEntry], previous: Set<String>, isFirstScan: Bool
  ) -> [TrackerEvent] {
    let vanished = downloads.indices.filter { partials[downloads[$0].partialName] == nil }
    guard !vanished.isEmpty else { return [] }

    var consumed = Set<String>()
    var matches: [Int: FolderEntry] = [:]

    func candidates(for download: TrackedDownload, _ kind: NameMatch) -> [FolderEntry] {
      finals.filter {
        !consumed.contains($0.name) && download.name.match(finalName: $0.name) == kind
          && download.baseline[$0.name] != FileFingerprint($0)
      }
    }
    // Exact names for everyone first, so that two downloads of one name cannot take each other's file.
    for index in vanished {
      if let match = candidates(for: downloads[index], .exact).first {
        matches[index] = match
        consumed.insert(match.name)
      }
    }
    for index in vanished where matches[index] == nil {
      let newest = candidates(for: downloads[index], .variant).max {
        ($0.modified ?? .distantPast, $0.name) < ($1.modified ?? .distantPast, $1.name)
      }
      if let newest {
        matches[index] = newest
        consumed.insert(newest.name)
      }
    }
    // Chrome's temporary name: only an unambiguous pairing counts.
    let opaque = vanished.filter { matches[$0] == nil && downloads[$0].name.isOpaque }
    if opaque.count == 1, let index = opaque.first, !isFirstScan {
      let arrivals = finals.filter { final in
        !consumed.contains(final.name) && !previous.contains(final.name)
          && !downloads.contains { $0.baseline[final.name] != nil }
          && (final.size ?? 0) >= downloads[index].received
      }
      if arrivals.count == 1, let arrival = arrivals.first {
        matches[index] = arrival
      }
    }

    var events: [TrackerEvent] = []
    var finishedIDs = Set<Int>()
    for index in vanished {
      let download = downloads[index]
      if let final = matches[index] {
        events.append(
          .finished(id: download.id, name: final.name, size: final.isDirectory ? nil : final.size))
        finishedIDs.insert(download.id)
      } else {
        downloads[index].missedScans += 1
        if downloads[index].missedScans >= Self.graceScans {
          events.append(.cancelled(id: download.id))
          finishedIDs.insert(download.id)
        }
      }
    }
    downloads.removeAll { finishedIDs.contains($0.id) }
    return events
  }

  // MARK: Sizes only

  /// Applies the sizes the tick read. Returns `true` when a partial file is missing, which only a
  /// full scan can explain.
  mutating func refresh(_ entries: [FolderEntry], now: Date) -> Bool {
    let byName = Dictionary(entries.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
    var needsFullScan = false
    for index in downloads.indices where !downloads[index].isDormant && !downloads[index].isPending
    {
      if let entry = byName[downloads[index].partialName] {
        update(&downloads[index], from: entry, now: now)
      } else {
        needsFullScan = true
      }
    }
    return needsFullScan
  }

  // MARK: Helpers

  private func update(_ download: inout TrackedDownload, from entry: FolderEntry, now: Date) {
    let received = entry.size ?? download.received
    if received > download.received {
      download.lastGrowth = now
      download.isDormant = false
    }
    download.received = received
    // A plist that could not be read for a moment must not turn the bar indeterminate.
    download.expected = Self.expectedSize(of: entry) ?? download.expected
    if now.timeIntervalSince(download.lastGrowth) > Self.stallTimeout {
      download.isDormant = true
    }
  }

  private static func baseline(
    for name: PartialName, in finals: [FolderEntry]
  ) -> [String: FileFingerprint] {
    var baseline: [String: FileFingerprint] = [:]
    for final in finals where name.match(finalName: final.name) != nil {
      baseline[final.name] = FileFingerprint(final)
    }
    return baseline
  }

  private static func expectedSize(of entry: FolderEntry) -> Int64? {
    guard let expected = entry.expectedSize, expected > 0 else { return nil }
    return expected
  }
}
