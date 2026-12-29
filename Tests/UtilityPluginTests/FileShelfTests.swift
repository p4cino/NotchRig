import Foundation
import NotchCore
import NotchPluginSDK
import NotchTestSupport
import Testing

@testable import PluginFileShelf

#if os(macOS)
  import AppKit
#endif

@Suite(.timeLimit(.minutes(1)))
@MainActor
struct FileShelfTests {
  private let folder: TemporaryFolder
  private let store = InMemoryStore()
  private let hub: NotchHub
  private let airDrop = FakeAirDrop()
  private let workspace = FakeWorkspace()
  private let id = FileShelfPlugin.manifest.id

  init() throws {
    folder = try TemporaryFolder()
    hub = NotchHub(store: store)
    try register(in: hub)
  }

  private func register(
    in hub: NotchHub,
    archive: any ArchiveService = ZipArchiveService()
  ) throws {
    let services = FileShelfServices(archive: archive, airDrop: airDrop, workspace: workspace)
    try hub.plugins.register(FileShelfPlugin.self) { FileShelfPlugin(services: services) }
  }

  private func activeModel(in hub: NotchHub? = nil) throws -> FileShelfModel {
    let plugin = try #require((hub ?? self.hub).plugins.activePlugin(id) as? FileShelfPlugin)
    return try #require(plugin.model)
  }

  private func perform(_ query: String) throws {
    let command = try #require(hub.commands.search(query).first)
    #expect(hub.commands.perform(command.id))
  }

  private var commandTitles: Set<String> { Set(hub.commands.search("").map(\.command.title)) }

  // MARK: Staging

  @Test func isEnabledByDefaultAndIdle() throws {
    #expect(FileShelfPlugin.manifest.isEnabledByDefault)
    #expect(FileShelfPlugin.manifest.permissions.isEmpty)
    #expect(try activeModel().items.isEmpty)
    #expect(hub.activities.ranked.isEmpty)
    #expect(commandTitles.isEmpty)
    #expect(store.storage.isEmpty)
  }

  @Test func droppingFilesOnCollapsedNotchExpandsAndStagesThem() throws {
    let files = [try folder.file("b.txt"), try folder.file("a.txt")]

    #expect(hub.fileDragEntered())
    #expect(hub.receiveDroppedFiles(files))

    #expect(hub.host.mode == .expanded)
    #expect(hub.expandedPlugin == id)
    #expect(try activeModel().items.map(\.name) == ["b.txt", "a.txt"])
  }

  @Test func sameFileIsStagedOnceHoweverItIsSpelled() throws {
    let model = try activeModel()
    model.stage(
      [
        "file:///shelf/a.txt", "file:///shelf/x/../a.txt", "file:///shelf/./a.txt",
        "file:///shelf//a.txt", "file:///shelf/%61.txt",
        "file:///shelf/folder", "file:///shelf/folder/",
      ].compactMap(URL.init(string:)))
    model.stage([URL(filePath: "/shelf/b.txt"), URL(filePath: "/shelf/a.txt")])

    #expect(model.items.map(\.id) == ["/shelf/a.txt", "/shelf/folder", "/shelf/b.txt"])
  }

  @Test func ignoresAnythingButFiles() throws {
    let model = try activeModel()
    model.stage([try #require(URL(string: "https://example.com/a.txt"))])
    #expect(model.items.isEmpty)
    #expect(hub.activities.ranked.isEmpty)
  }

  @Test func readsMetadataAndNoticesDeletedFiles() async throws {
    let model = try activeModel()
    let file = try folder.file("note.txt", "12345")
    try folder.file("sub/inner.txt")
    model.stage([file, folder.url.appending(path: "sub"), folder.url.appending(path: "gone")])
    await model.refreshStatuses().value

    #expect(model.items.map(\.status) == [.file(byteCount: 5), .directory, .missing])
    #expect(model.items.map(\.isDirectory) == [false, true, false])
    #expect(model.items.map(\.isMissing) == [false, false, true])

    try FileManager.default.removeItem(at: file)
    await model.refreshStatuses().value
    #expect(model.items.first?.isMissing == true)
  }

  @Test func activityShowsNumberOfFilesAndYieldsToOtherPlugins() throws {
    let model = try activeModel()
    model.stage([URL(filePath: "/shelf/a"), URL(filePath: "/shelf/b")])
    let activity = try #require(hub.activities.visible.first?.activity)
    #expect(activity.content == .text("2"))
    #expect(activity.priority == .ambient)

    model.remove(try #require(model.items.first))
    #expect(hub.activities.visible.first?.activity.content == .text("1"))
    model.remove(try #require(model.items.first))
    #expect(hub.activities.visible.isEmpty)
    #expect(commandTitles.isEmpty)
  }

  // MARK: Commands

  @Test func commandsAreOfferedOnlyForStagedFilesAndClearEmptiesTheShelf() throws {
    let model = try activeModel()
    model.stage([URL(filePath: "/shelf/a")])
    #expect(commandTitles == ["Clear File Shelf", "AirDrop Staged Files", "Zip Staged Files"])

    try perform("clear file shelf")
    #expect(model.items.isEmpty)
    #expect(hub.activities.ranked.isEmpty)
    #expect(commandTitles.isEmpty)
  }

  @Test func airDropSendsExistingFilesAndReportsMissingOnes() async throws {
    let model = try activeModel()
    let file = try folder.file("a.txt")
    model.stage([file, folder.url.appending(path: "gone.txt")])

    try perform("airdrop")
    try await wait { !airDrop.shared.isEmpty }

    #expect(airDrop.shared.map { $0.map(\.lastPathComponent) } == [["a.txt"]])
    #expect(model.notice == "1 file is missing.")
    #expect(model.items.count == 2, "sharing must not empty the shelf")
  }

  @Test func airDropReportsThatItIsUnavailable() async throws {
    airDrop.isAvailable = false
    let model = try activeModel()
    model.stage([try folder.file("a.txt")])
    model.airDropStagedFiles()
    try await wait { model.notice != nil }
    #expect(model.notice == "AirDrop cannot send these files.")
  }

  @Test func zipCommandCreatesArchiveAndUnzipRestoresIt() async throws {
    let model = try activeModel()
    model.stage([try folder.file("a.txt", "A"), try folder.file("b.txt", "B")])

    try perform("zip staged")
    #expect(model.archiveJob?.kind == .zip)
    #expect(commandTitles == ["Clear File Shelf", "AirDrop Staged Files", "Cancel Archiving"])
    try await wait { model.archiveJob == nil }

    #expect(model.notice == nil)
    #expect(model.items.map(\.name) == ["a.txt", "b.txt", "Archive.zip"])
    let archive = try #require(model.items.last)
    #expect(archive.isArchive)

    model.unzip(archive)
    try await wait { model.archiveJob == nil }
    #expect(model.items.last?.name == "Archive")
    #expect(try folder.text("Archive/a.txt") == "A")
    #expect(try folder.text("Archive/b.txt") == "B")
  }

  @Test func zipKeepsNoticeAboutMissingFilesAndFailsWithoutAny() async throws {
    let model = try activeModel()
    let missing = folder.url.appending(path: "gone.txt")
    model.stage([missing])
    model.zipStagedFiles()
    try await wait { model.archiveJob == nil }
    #expect(model.notice == ArchiveError.nothingToArchive.errorDescription)

    model.stage([try folder.file("a.txt")])
    model.zipStagedFiles()
    try await wait { model.archiveJob == nil }
    #expect(model.notice == "1 file is missing.")
    #expect(model.items.last?.name == "a.txt.zip")
  }

  // MARK: Pinned folders

  @Test func pinnedFoldersSurviveRelaunch() async throws {
    let file = try folder.file("work/a.txt")
    let work = file.deletingLastPathComponent()
    let model = try activeModel()
    await model.pin([work, file, work]).value
    #expect(model.pinnedFolders.map(\.name) == ["work"], "only folders, and each only once")

    let relaunched = NotchHub(store: store)
    try register(in: relaunched)
    let restored = try activeModel(in: relaunched)
    #expect(restored.pinnedFolders.map(\.id) == model.pinnedFolders.map(\.id))
    #expect(restored.items.isEmpty, "staged files are temporary")

    restored.unpin(try #require(restored.pinnedFolders.first))
    let relaunchedAgain = NotchHub(store: store)
    try register(in: relaunchedAgain)
    #expect(try activeModel(in: relaunchedAgain).pinnedFolders.isEmpty)
  }

  @Test func damagedPinnedFoldersFallBackToNone() throws {
    let store = InMemoryStore()
    store.setData(Data("{}".utf8), forKey: "plugin.\(id).\(FileShelfModel.pinnedFoldersKey)")
    let hub = NotchHub(store: store)
    try register(in: hub)
    #expect(try activeModel(in: hub).pinnedFolders.isEmpty)
  }

  @Test func sanitizesAndDeduplicatesStoredPinnedFolders() throws {
    let store = InMemoryStore()
    let paths = ["", "relative/dir", "/tmp/work", "/tmp/work/"]
    try store.setValue(paths, forKey: "plugin.\(id).\(FileShelfModel.pinnedFoldersKey)")
    let hub = NotchHub(store: store)
    try register(in: hub)
    #expect(try activeModel(in: hub).pinnedFolders.map(\.id) == ["/tmp/work"])
  }

  @Test func choosesAndOpensPinnedFolders() async throws {
    workspace.foldersToChoose = []
    let model = try activeModel()
    model.choosePinnedFolders()
    await settle()
    #expect(model.pinnedFolders.isEmpty)
    #expect(store.storage.isEmpty, "cancelling the picker must not write preferences")

    workspace.foldersToChoose = [folder.url]
    model.choosePinnedFolders()
    try await wait { !model.pinnedFolders.isEmpty }

    let pinned = try #require(model.pinnedFolders.first)
    model.openPinnedFolder(pinned)
    #expect(workspace.opened == [pinned.url])
    #expect(model.notice == nil)

    workspace.canOpen = false
    model.openPinnedFolder(pinned)
    #expect(model.notice == "“\(pinned.name)” could not be opened.")
  }

  @Test func clearingShelfCancelsPendingAirDropAndDeletedUnzipRefreshesStatus() async throws {
    let model = try activeModel()
    model.airDropStagedFiles()
    await settle()
    #expect(airDrop.shared.isEmpty)

    let file = try folder.file("a.txt")
    model.stage([file])
    model.airDropStagedFiles()
    model.clear()
    await settle()
    #expect(airDrop.shared.isEmpty, "cleared files must not be sent to AirDrop")

    let archive = try await ZipArchiveService().zip([file], into: folder.url)
    model.stage([archive])
    await model.refreshStatuses().value
    try FileManager.default.removeItem(at: archive)

    model.unzip(try #require(model.items.first))
    try await wait { model.archiveJob == nil && model.items.first?.isMissing == true }
    #expect(model.notice != nil)
    #expect(model.items.first?.isMissing == true)
  }

  // MARK: Cancelling and disabling

  @Test func cancelledJobLeavesShelfReadyForTheNextOne() async throws {
    let archive = StalledArchive()
    let hub = NotchHub(store: InMemoryStore())
    try register(in: hub, archive: archive)
    let model = try activeModel(in: hub)
    model.stage([try folder.file("a.txt")])

    model.zipStagedFiles()
    model.zipStagedFiles()
    while await archive.startedJobs == 0 { try await Task.sleep(for: .milliseconds(5)) }
    model.cancelArchiveJob()
    #expect(model.archiveJob == nil)
    while await archive.cancelledJobs == 0 { try await Task.sleep(for: .milliseconds(5)) }
    await settle()

    #expect(await archive.startedJobs == 1, "only one job may run at a time")
    #expect(model.notice == nil, "cancelling is not an error")
    model.zipStagedFiles()
    #expect(model.archiveJob != nil)
    model.cancelArchiveJob()
  }

  @Test func disablingStopsEverything() async throws {
    let archive = StalledArchive()
    let hub = NotchHub(store: InMemoryStore())
    try register(in: hub, archive: archive)
    weak var model: FileShelfModel?
    try {
      model = try activeModel(in: hub)
      model?.stage([try folder.file("a.txt")])
      model?.zipStagedFiles()
    }()
    while await archive.startedJobs == 0 { try await Task.sleep(for: .milliseconds(5)) }
    #expect(!hub.activities.ranked.isEmpty)

    hub.plugins.setEnabled(false, for: id)
    #expect(hub.activities.ranked.isEmpty)
    #expect(hub.commands.search("").isEmpty)
    #expect(!hub.fileDragEntered())

    while await archive.cancelledJobs == 0 { try await Task.sleep(for: .milliseconds(5)) }
    try await wait { model == nil }
    #expect(model == nil, "the model must be released")
    #expect(hub.activities.ranked.isEmpty)
    #expect(hub.commands.search("").isEmpty)

    hub.plugins.setEnabled(true, for: id)
    #expect(try activeModel(in: hub).items.isEmpty)
  }

  #if os(macOS)
    @Test func draggedFileRefersToTheOriginal() throws {
      let file = try folder.file("a b.txt")
      let writer = FileDragView(file: file).draggingItem.item as? any NSPasteboardWriting
      let pasteboard = NSPasteboard.withUniqueName()
      defer { pasteboard.releaseGlobally() }

      #expect(pasteboard.writeObjects([try #require(writer)]))
      let urls = pasteboard.readObjects(
        forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
      #expect((urls as? [URL])?.map(\.path) == [file.path])
    }

    @Test func systemServicesDoNothingUntilUsed() throws {
      let hub = NotchHub(store: InMemoryStore())
      try hub.plugins.register(FileShelfPlugin.self) { FileShelfPlugin() }
      #expect(hub.plugins.entries.map(\.state) == [.active])
      #expect(hub.plugins.activePlugin(id)?.makeExpandedView() != nil)
    }
  #endif
}
