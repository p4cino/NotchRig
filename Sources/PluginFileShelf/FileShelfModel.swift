import Foundation
import NotchPluginSDK
import Observation

/// State and behaviour of the shelf: staged files, pinned folders and at most one archive job.
@Observable
@MainActor
final class FileShelfModel {
  struct ArchiveJob: Identifiable, Hashable {
    enum Kind: Hashable {
      case zip
      case unzip
    }

    let id = UUID()
    let kind: Kind
  }

  static let activityKey = "shelf"
  static let pinnedFoldersKey = "pinnedFolders"

  /// In the order in which they were dropped.
  private(set) var items: [FileShelfItem] = []
  private(set) var pinnedFolders: [FileShelfItem]
  private(set) var archiveJob: ArchiveJob?
  /// Explains why the last action did not do everything the user asked for.
  private(set) var notice: String?

  @ObservationIgnored private let context: PluginContext
  @ObservationIgnored private let services: FileShelfServices
  @ObservationIgnored private var archiveTask: Task<Void, Never>?
  @ObservationIgnored private var airDropTask: Task<Void, Never>?
  @ObservationIgnored private var refreshTask: Task<Void, Never>?
  @ObservationIgnored private var isChoosingFolders = false

  init(context: PluginContext, services: FileShelfServices) {
    self.context = context
    self.services = services
    let paths = context.preference([String].self, forKey: Self.pinnedFoldersKey) ?? []
    pinnedFolders = Self.merging(
      paths
        .filter { $0.hasPrefix("/") }
        .compactMap { FileShelfItem(URL(filePath: $0, directoryHint: .isDirectory)) },
      into: []
    )
  }

  // MARK: Staging

  /// Adds files that are not on the shelf yet.
  func stage(_ urls: [URL]) {
    notice = nil
    items = Self.merging(urls.compactMap(FileShelfItem.init), into: items)
    shelfDidChange()
    refreshStatuses()
  }

  func remove(_ item: FileShelfItem) {
    items.removeAll { $0.id == item.id }
    if items.isEmpty {
      airDropTask?.cancel()
      airDropTask = nil
    }
    shelfDidChange()
  }

  func clear() {
    airDropTask?.cancel()
    airDropTask = nil
    notice = nil
    items = []
    shelfDidChange()
  }

  /// Reads sizes and finds files that were moved or deleted. Nothing watches the files, so call it
  /// whenever the shelf becomes visible.
  @discardableResult
  func refreshStatuses() -> Task<Void, Never> {
    refreshTask?.cancel()
    let urls = (items + pinnedFolders).map(\.url)
    let task = context.run { [weak self] in
      let statuses = await FileStatus.read(urls)
      guard !Task.isCancelled else { return }
      self?.apply(statuses)
    }
    refreshTask = task
    return task
  }

  // MARK: AirDrop

  func airDropStagedFiles() {
    guard !items.isEmpty else { return }
    airDropTask?.cancel()
    notice = nil
    let urls = items.map(\.url)
    airDropTask = context.run { [weak self] in
      guard let result = await self?.existingFiles(among: urls), !Task.isCancelled else { return }
      self?.completeAirDrop(result)
    }
  }

  private func completeAirDrop(_ result: (files: [URL], notice: String?)) {
    airDropTask = nil
    let stagedIDs = Set(items.map(\.id))
    let files = result.files.filter { stagedIDs.contains($0.path) }
    notice = result.notice
    if !files.isEmpty, !services.airDrop.share(files) {
      notice = L10n.string("AirDrop cannot send these files.")
    }
  }

  // MARK: Archives

  /// Archives the staged files next to the first one and stages the result.
  func zipStagedFiles() {
    let urls = items.map(\.url)
    guard !urls.isEmpty else { return }
    runArchiveJob(.zip) { [weak self, archive = services.archive] in
      guard let result = await self?.existingFiles(among: urls) else { throw CancellationError() }
      guard let first = result.files.first else { throw ArchiveError.nothingToArchive }
      let output = try await archive.zip(result.files, into: first.deletingLastPathComponent())
      return (output, result.notice)
    }
  }

  /// Expands a staged archive next to itself and stages the result.
  func unzip(_ item: FileShelfItem) {
    runArchiveJob(.unzip) { [archive = services.archive] in
      (try await archive.unzip(item.url), nil)
    }
  }

  func cancelArchiveJob() {
    archiveTask?.cancel()
    archiveTask = nil
    archiveJob = nil
    refreshCommands()
  }

  private func runArchiveJob(
    _ kind: ArchiveJob.Kind,
    _ operation: @escaping @MainActor () async throws -> (result: URL, notice: String?)
  ) {
    guard archiveJob == nil else { return }
    notice = nil
    let job = ArchiveJob(kind: kind)
    archiveJob = job
    refreshCommands()
    archiveTask = context.run { [weak self] in
      do {
        let outcome = try await operation()
        self?.finish(job) {
          $0.stage([outcome.result])
          $0.notice = outcome.notice
        }
      } catch {
        self?.finish(job) {
          $0.notice = error.localizedDescription
          $0.refreshStatuses()
        }
      }
    }
  }

  /// Ignores a job that was cancelled in the meantime.
  private func finish(_ job: ArchiveJob, _ update: (FileShelfModel) -> Void) {
    guard archiveJob == job else { return }
    archiveTask = nil
    archiveJob = nil
    update(self)
    refreshCommands()
  }

  // MARK: Pinned folders

  /// Pins the folders among `urls`. Anything else is ignored.
  @discardableResult
  func pin(_ urls: [URL]) -> Task<Void, Never> {
    let candidates = urls.compactMap(FileShelfItem.init)
    return context.run { [weak self] in
      guard !candidates.isEmpty else { return }
      let statuses = await FileStatus.read(candidates.map(\.url))
      guard !Task.isCancelled else { return }
      let folders = candidates.compactMap { item -> FileShelfItem? in
        guard statuses[item.url] == .directory else { return nil }
        var item = item
        item.status = .directory
        return item
      }
      self?.addPinnedFolders(folders)
    }
  }

  func unpin(_ folder: FileShelfItem) {
    pinnedFolders.removeAll { $0.id == folder.id }
    savePinnedFolders()
  }

  func isPinned(_ item: FileShelfItem) -> Bool {
    pinnedFolders.contains { $0.id == item.id }
  }

  func openPinnedFolder(_ folder: FileShelfItem) {
    notice = nil
    if !services.workspace.open(folder.url) {
      notice = L10n.format("“%@” could not be opened.", folder.name)
      refreshStatuses()
    }
  }

  func choosePinnedFolders() {
    guard !isChoosingFolders else { return }
    isChoosingFolders = true
    context.run { [weak self, workspace = services.workspace] in
      let folders = await workspace.chooseFolders()
      self?.isChoosingFolders = false
      guard !Task.isCancelled, !folders.isEmpty else { return }
      self?.pin(folders)
    }
  }

  private func addPinnedFolders(_ folders: [FileShelfItem]) {
    let merged = Self.merging(folders, into: pinnedFolders)
    guard merged.count != pinnedFolders.count else { return }
    pinnedFolders = merged
    savePinnedFolders()
    refreshStatuses()
  }

  private func savePinnedFolders() {
    do {
      try context.setPreference(pinnedFolders.map(\.id), forKey: Self.pinnedFoldersKey)
    } catch PluginContextError.inactive {
      // The expanded view can outlive the plugin by one update; its last write is obsolete.
    } catch {
      assertionFailure("Paths must always be encodable: \(error)")
    }
  }

  // MARK: Helpers

  /// Appends the new items in order and skips those that are already present.
  private static func merging(
    _ newItems: [FileShelfItem],
    into items: [FileShelfItem]
  ) -> [FileShelfItem] {
    var knownIDs = Set(items.map(\.id))
    return items + newItems.filter { knownIDs.insert($0.id).inserted }
  }

  private func apply(_ statuses: [URL: FileStatus]) {
    func update(_ item: FileShelfItem) -> FileShelfItem {
      var item = item
      item.status = statuses[item.url] ?? item.status
      return item
    }
    items = items.map(update)
    pinnedFolders = pinnedFolders.map(update)
  }

  /// Leaves out files that are gone, and reports how many are missing.
  private func existingFiles(among urls: [URL]) async -> (files: [URL], notice: String?) {
    let statuses = await FileStatus.read(urls)
    guard !Task.isCancelled else { return ([], nil) }
    apply(statuses)
    let existing = urls.filter { statuses[$0] != .missing }
    let missingCount = urls.count - existing.count
    let notice =
      switch missingCount {
      case 0: nil as String?
      case 1: L10n.string("1 file is missing.")
      default: L10n.format("%lld files are missing.", missingCount)
      }
    return (existing, notice)
  }

  // MARK: Live Activity and commands

  private func shelfDidChange() {
    if items.isEmpty {
      context.endActivity(key: Self.activityKey)
    } else {
      // Ambient, because files at rest must not take the notch over from a running timer.
      context.publish(
        LiveActivity(
          key: Self.activityKey,
          title: L10n.string("File Shelf"),
          systemImage: "tray.full",
          content: .text("\(items.count)"),
          priority: .ambient
        ))
    }
    refreshCommands()
  }

  /// Offers only the actions that make sense in the current state.
  private func refreshCommands() {
    var commands: [PluginCommand] = []
    if !items.isEmpty {
      commands.append(
        command("clear", L10n.string("Clear File Shelf"), ["remove", "empty", "files"], "trash") {
          $0.clear()
        })
      commands.append(
        command(
          "airdrop", L10n.string("AirDrop Staged Files"), ["share", "send", "shelf"],
          "square.and.arrow.up"
        ) { $0.airDropStagedFiles() })
      if archiveJob == nil {
        commands.append(
          command(
            "zip", L10n.string("Zip Staged Files"), ["compress", "archive", "shelf"], "doc.zipper"
          ) {
            $0.zipStagedFiles()
          })
      }
    }
    if archiveJob != nil {
      commands.append(
        command(
          "archive.cancel", L10n.string("Cancel Archiving"), ["zip", "unzip", "stop"], "xmark"
        ) {
          $0.cancelArchiveJob()
        })
    }
    context.setCommands(commands)
  }

  private func command(
    _ key: String,
    _ title: String,
    _ keywords: [String],
    _ systemImage: String,
    action: @escaping @MainActor @Sendable (FileShelfModel) -> Void
  ) -> PluginCommand {
    PluginCommand(key: key, title: title, keywords: keywords, systemImage: systemImage) {
      [weak self] in
      self.map(action)
    }
  }
}
