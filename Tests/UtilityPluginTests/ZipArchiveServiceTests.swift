import Foundation
import NotchTestSupport
import Testing

@testable import PluginFileShelf

@Suite(.timeLimit(.minutes(1)))
struct ZipArchiveServiceTests {
  private let folder: TemporaryFolder
  private let service = ZipArchiveService()

  init() throws {
    folder = try TemporaryFolder()
  }

  private func write(_ archive: Data, as name: String = "evil.zip") throws -> URL {
    let url = folder.url.appending(path: name)
    try archive.write(to: url)
    return url
  }

  // MARK: Round trips

  @Test func roundTripKeepsContentsPermissionsAndLinks() async throws {
    let script = try folder.file("project/bin/run.sh", "#!/bin/sh")
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    try folder.file("project/zażółć/ćma.txt", "ż")
    try FileManager.default.createSymbolicLink(
      atPath: folder.url.appending(path: "project/latest").path, withDestinationPath: "bin/run.sh")

    let archive = try await service.zip(
      [folder.url.appending(path: "project")], into: folder.url)
    #expect(archive.lastPathComponent == "project.zip")
    let result = try await service.unzip(archive)

    #expect(result.lastPathComponent == "project 2", "the original must not be touched")
    #expect(try folder.names(in: "project 2") == ["bin", "latest", "zażółć"])
    #expect(try folder.text("project 2/zażółć/ćma.txt") == "ż")
    let files = FileManager.default
    #expect(
      try files.destinationOfSymbolicLink(atPath: result.appending(path: "latest").path)
        == "bin/run.sh")
    let attributes = try files.attributesOfItem(atPath: result.appending(path: "bin/run.sh").path)
    #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o755)
  }

  @Test func namesThatLookLikeOptionsOrPatternsAreTakenLiterally() async throws {
    let names = ["-", "--help", "-rf", "$(touch pwned)", "*", "[ab].txt", "a;b", "it's \"x\""]
    let items = try names.map { try folder.file("in/\($0)", $0) }
    // A pattern would also match this one.
    try folder.file("in/a.txt")

    let archive = try await service.zip(items, into: folder.url)
    _ = try await service.unzip(archive)

    #expect(try folder.names() == ["Archive", "Archive.zip", "in"])
    #expect(try Set(folder.names(in: "Archive")) == Set(names))
    for name in names {
      #expect(try folder.text("Archive/\(name)") == name)
    }
  }

  @Test func archiveNamedLikeAPatternIsTakenLiterally() async throws {
    _ = try write(ZipBuilder.archive([.init("wrong.txt")]), as: "a.zip")
    let archive = try write(ZipBuilder.archive([.init("right.txt")]), as: "[a].zip")
    #expect(try await service.unzip(archive).lastPathComponent == "right.txt")
  }

  @Test func sameNamesFromDifferentFoldersDoNotOverwriteEachOther() async throws {
    let items = [
      try folder.file("one/note.txt", "1"), try folder.file("two/note.txt", "2"),
      try folder.file("two/note 2.txt", "taken"), try folder.file("three/NOTE.txt", "3"),
    ]
    let archive = try await service.zip(items, into: folder.url)
    let result = try await service.unzip(archive)

    #expect(
      try Set(folder.names(in: result.lastPathComponent)) == [
        "note.txt", "note 2.txt", "note 3.txt", "NOTE 4.txt",
      ])
    #expect(try folder.text("Archive/note.txt") == "1")
    #expect(try folder.text("Archive/note 2.txt") == "taken")
    #expect(try folder.text("Archive/note 3.txt") == "2")
    #expect(try folder.text("Archive/NOTE 4.txt") == "3")
  }

  @Test(arguments: [("Readme", "README"), ("σ", "ς"), ("s", "ſ"), ("\u{e9}", "e\u{301}")])
  func recognizesNamesThatCollideOnMacVolumes(first: String, second: String) {
    #expect(FileNaming.collisionKey(first) == FileNaming.collisionKey(second))
  }

  @Test func archivesNeverReplaceExistingFiles() async throws {
    let file = try folder.file("a.txt", "A")
    try folder.file("a.txt.zip", "mine")
    let archive = try await service.zip([file], into: folder.url)
    #expect(archive.lastPathComponent == "a.txt 2.zip")
    #expect(try folder.text("a.txt.zip") == "mine")

    #expect(try await service.unzip(archive).lastPathComponent == "a 2.txt")
    #expect(try folder.text("a.txt") == "A")
  }

  @Test(arguments: [0o040755, 0o040555, 0o040111] as [UInt16])
  func leavesOutResourceForks(mode: UInt16) async throws {
    let archive = try write(
      ZipBuilder.archive([
        .init("a.txt"), .init("b.txt"), .init("__MACOSX/", mode: mode), .init("__MACOSX/._a.txt"),
      ]), as: "mac.zip")
    let result = try await service.unzip(archive)
    #expect(try folder.names(in: result.lastPathComponent) == ["a.txt", "b.txt"])
  }

  @Test func rejectsArchiveWithOnlyResourceForksAsEmpty() async throws {
    let archive = try write(
      ZipBuilder.archive([.init("__MACOSX/", mode: 0o040755), .init("__MACOSX/._a.txt")]),
      as: "forks.zip")
    await #expect(throws: ArchiveError.empty) { try await service.unzip(archive) }
    #expect(try folder.names() == ["forks.zip"])
  }

  @Test(arguments: [".zip", "..zip", "...zip"])
  func sanitizesDotArchiveNames(name: String) async throws {
    let archive = try write(ZipBuilder.archive([.init("a.txt"), .init("b.txt")]), as: name)
    let result = try await service.unzip(archive)
    #expect(result.lastPathComponent == "Archive")
    #expect(try folder.names(in: "Archive") == ["a.txt", "b.txt"])
  }

  @Test func readOnlyFoldersStayReadOnlyAndCanBeMoved() async throws {
    let archive = try write(
      ZipBuilder.archive([
        .init("locked/", mode: 0o040555), .init("locked/inner/", mode: 0o040555),
        .init("locked/inner/a.txt", mode: 0o100444),
      ]), as: "in.zip")
    let result = try await service.unzip(archive)
    defer { try? FileManager.default.makeFoldersWritable(in: result) }

    #expect(try folder.names(in: "locked/inner") == ["a.txt"])
    #expect(try FileManager.default.permissions(of: result) == 0o555)
  }

  @Test(arguments: [0o555, 0o111, 0o000])
  func discardsLockedFolders(permissions: Int) throws {
    try folder.file("workspace/locked/inner/a.txt")
    for path in ["workspace/locked/inner", "workspace/locked"] {
      try FileManager.default.setPermissions(permissions, of: folder.url.appending(path: path))
    }
    FileManager.default.discard(folder.url.appending(path: "workspace"))
    #expect(try folder.names().isEmpty)
  }

  @Test func makeFoldersWritableNeverFollowsSymlink() throws {
    try folder.file("target/a.txt")
    let target = folder.url.appending(path: "target")
    try FileManager.default.setPermissions(0o555, of: target)
    defer { try? FileManager.default.setPermissions(0o700, of: target) }
    let link = folder.url.appending(path: "link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

    try FileManager.default.makeFoldersWritable(in: link)
    #expect(try FileManager.default.permissions(of: target) == 0o555)
  }

  // MARK: Unsafe and broken archives

  @Test(arguments: [
    "../evil.txt", "a/../../evil.txt", "a/..", "..", "/tmp/evil.txt", "..\\evil.txt",
    "a\\..\\..\\evil.txt", "\\evil.txt", "../\u{301}evil.txt", "", ".", "./", "./.",
  ])
  func rejectsEntriesOutsideTheFolder(name: String) async throws {
    let archive = try write(ZipBuilder.archive([.init("fine.txt"), .init(name)]))
    await #expect(throws: ArchiveError.unsafeEntry(name)) {
      try await service.unzip(archive)
    }
    #expect(try folder.names() == ["evil.zip"], "nothing may be extracted")
  }

  @Test func rejectsUnsafeNameHiddenInExtraField() async throws {
    let entry = ZipBuilder.Entry("fine.txt", extra: ZipBuilder.unicodeName("../evil.txt"))
    let archive = try write(ZipBuilder.archive([entry]))
    await #expect(throws: ArchiveError.unsafeEntry("../evil.txt")) {
      try await service.unzip(archive)
    }
  }

  @Test func rejectsSeveralNamesInExtraFields() async throws {
    let names = ZipBuilder.unicodeName("fine.txt") + ZipBuilder.unicodeName("../evil.txt")
    let archive = try write(ZipBuilder.archive([.init("fine.txt", extra: names)]))
    await #expect(throws: ArchiveError.malformed) { try await service.unzip(archive) }
  }

  @Test func rejectsLocalHeaderDisagreements() async throws {
    var mismatchedName = ZipBuilder.Entry("fine.txt")
    mismatchedName.localName = Array("../evil.txt".utf8)
    await #expect(throws: ArchiveError.malformed) {
      try await service.unzip(write(ZipBuilder.archive([mismatchedName])))
    }

    var localUnicodeEscape = ZipBuilder.Entry("fine.txt")
    localUnicodeEscape.localExtra = ZipBuilder.unicodeName("../evil.txt")
    await #expect(throws: ArchiveError.unsafeEntry("../evil.txt")) {
      try await service.unzip(write(ZipBuilder.archive([localUnicodeEscape])))
    }

    var differingUnicode = ZipBuilder.Entry("fine.txt", extra: ZipBuilder.unicodeName("a.txt"))
    differingUnicode.localExtra = ZipBuilder.unicodeName("b.txt")
    await #expect(throws: ArchiveError.malformed) {
      try await service.unzip(write(ZipBuilder.archive([differingUnicode])))
    }

    var localEncrypted = ZipBuilder.Entry("fine.txt")
    localEncrypted.localFlags = 1
    await #expect(throws: ArchiveError.encrypted) {
      try await service.unzip(write(ZipBuilder.archive([localEncrypted])))
    }
  }

  @Test func rejectsTruncatedExtraFieldsAndMultiDiskArchives() async throws {
    let truncatedExtra: [UInt8] = [0x55, 0x54, 0xFF, 0x00, 0x01]
    await #expect(throws: ArchiveError.malformed) {
      try await service.unzip(write(ZipBuilder.archive([.init("a.txt", extra: truncatedExtra)])))
    }

    let shortUnicode: [UInt8] = [0x75, 0x70, 0x02, 0x00, 0x01, 0x00]
    await #expect(throws: ArchiveError.malformed) {
      try await service.unzip(write(ZipBuilder.archive([.init("a.txt", extra: shortUnicode)])))
    }

    await #expect(throws: ArchiveError.malformed) {
      try await service.unzip(write(ZipBuilder.archive([.init("a.txt")], disk: 1)))
    }
  }

  @Test func rejectsSecondDirectoryHiddenInAComment() async throws {
    let archive = try write(
      ZipBuilder.archive(hiding: .init("../evil.txt"), behind: .init("fine.txt")))
    await #expect(throws: ArchiveError.malformed) { try await service.unzip(archive) }
    #expect(try folder.names() == ["evil.zip"])
  }

  @Test(arguments: [0o040111, 0o040333, 0o040666] as [UInt16])
  func rejectsFoldersThatCannotBeSearchedForLinks(mode: UInt16) async throws {
    let entries: [ZipBuilder.Entry] = [.init("locked/", mode: mode), .init("locked/a.txt")]
    for entries in [entries, entries + [.init("b.txt")]] {
      let archive = try write(ZipBuilder.archive(entries))
      await #expect(throws: ArchiveError.unsafeEntry("locked")) {
        try await service.unzip(archive)
      }
      #expect(try folder.names() == ["evil.zip"])
    }
  }

  @Test func rejectsWritingThroughALink() async throws {
    let archive = try write(
      ZipBuilder.archive([.init("Link", mode: ZipBuilder.symbolicLink), .init("link/evil.txt")]))
    await #expect(throws: ArchiveError.unsafeEntry("link/evil.txt")) {
      try await service.unzip(archive)
    }
    #expect(try folder.names() == ["evil.zip"])
  }

  @Test func rejectsEntryCollidingWithALink() async throws {
    let archive = try write(
      ZipBuilder.archive([.init("Link", mode: ZipBuilder.symbolicLink), .init("link")]))
    await #expect(throws: ArchiveError.unsafeEntry("link")) {
      try await service.unzip(archive)
    }
    #expect(try folder.names() == ["evil.zip"])
  }

  @Test func rejectsNamesInOldCodePagesNextToLinks() async throws {
    var entry = ZipBuilder.Entry("")
    entry.name = [0x84] + Array("/evil.txt".utf8)
    entry.system = 0
    try ExtractionPolicy.validate(
      ZipListing(contentsOf: write(ZipBuilder.archive([entry]))).entries)

    let link = ZipBuilder.Entry("ä", mode: ZipBuilder.symbolicLink)
    let archive = try write(ZipBuilder.archive([link, entry]))
    await #expect(throws: ArchiveError.unsafeEntry("\u{FFFD}/evil.txt")) {
      try await service.unzip(archive)
    }
  }

  @Test(arguments: ["../../outside.txt", "/etc/passwd"])
  func rejectsRealArchiveWithLinkToTheOutside(destination: String) async throws {
    try folder.file("in/a.txt")
    try FileManager.default.createSymbolicLink(
      atPath: folder.url.appending(path: "in/link").path, withDestinationPath: destination)
    let source = folder.url.appending(path: "in")
    #expect(throws: ArchiveError.unsafeEntry("link")) {
      try ExtractionPolicy.validateLinks(in: source)
    }

    // Some versions of `unzip` refuse such a link themselves and fail with a status instead.
    let archive = try await service.zip([source], into: folder.url)
    await #expect(throws: ArchiveError.self) { try await service.unzip(archive) }
    #expect(try folder.names() == ["in", "in.zip"])
  }

  @Test(arguments: [
    ("a", 0, true), ("a/b", 0, true), ("../a", 1, true), ("../../a", 2, true), ("..", 1, true),
    ("..a/b", 0, true), ("./../a", 1, true), ("./../a", 0, false),
    ("..", 0, false), ("../a", 0, false), ("../../a", 1, false), ("/a", 5, false),
    ("a/../b", 5, false), ("../a/..", 5, false), ("", 5, false),
  ])
  func judgesLinkDestinations(destination: String, depth: Int, isSafe: Bool) {
    #expect(ExtractionPolicy.isSafeLink(to: destination, atDepth: depth) == isSafe)
  }

  @Test func rejectsEncryptedAndEmptyArchives() async throws {
    let encrypted = try write(ZipBuilder.archive([.init("a.txt", flags: 1)]))
    await #expect(throws: ArchiveError.encrypted) { try await service.unzip(encrypted) }
    let empty = try write(ZipBuilder.archive([]))
    await #expect(throws: ArchiveError.empty) { try await service.unzip(empty) }
  }

  @Test func rejectsMalformedArchives() async throws {
    let entries = [ZipBuilder.Entry("a.txt")]
    let valid = ZipBuilder.archive(entries)
    let broken = [
      Data(), Data("not an archive, but long enough to hold an end record".utf8),
      valid.dropFirst(), valid.dropLast(), valid + [0],
      ZipBuilder.archive(entries, declaredCount: 2), ZipBuilder.archive(entries, gap: 8),
      ZipBuilder.archive(entries, comment: Array(ZipBuilder.archive([]))) + [0],
      ZipBuilder.overlappingZip64Records(),
    ]
    for data in broken {
      let archive = try write(Data(data))
      await #expect(throws: ArchiveError.malformed) { try await service.unzip(archive) }
    }
    #expect(try folder.names() == ["evil.zip"])
  }

  @Test func damagedArchivesNeverCrash() async throws {
    try folder.file("a.txt", "A")
    _ = try await CommandLineTool.run(
      "/usr/bin/zip", ["-q", "-fz", "big.zip", "a.txt"], in: folder.url)
    let valid = try Data(contentsOf: folder.url.appending(path: "big.zip"))
    for index in valid.indices {
      for byte: UInt8 in [0, 1, 0x7F, 0xFF] {
        var damaged = valid
        damaged[index] = byte
        // Only a crash would be a failure: not every byte matters.
        _ = try? ZipListing(contentsOf: write(damaged))
      }
    }
  }

  @Test func listsEntriesOfArchiveWithComment() throws {
    let archive = try write(
      ZipBuilder.archive([.init("a"), .init("b", mode: ZipBuilder.symbolicLink)], comment: [1, 2]))
    let entries = try ZipListing(contentsOf: archive).entries
    #expect(entries.map(\.name) == [Array("a".utf8), Array("b".utf8)])
    #expect(entries.map(\.isSymbolicLink) == [false, true])
  }

  @Test func listsEntriesOfZip64Archive() async throws {
    try folder.file("a.txt", "A")
    let status = try await CommandLineTool.run(
      "/usr/bin/zip", ["-q", "-fz", "big.zip", "a.txt"], in: folder.url)
    #expect(status == 0)
    let archive = folder.url.appending(path: "big.zip")
    let end64 = Data([0x50, 0x4b, 0x06, 0x06])
    #expect(try Data(contentsOf: archive).range(of: end64) != nil, "must really be ZIP64")
    #expect(try ZipListing(contentsOf: archive).entries.map(\.name) == [Array("a.txt".utf8)])
  }

  // MARK: Failures and cancellation

  @Test func failedArchiveLeavesNothingBehind() async throws {
    let missing = folder.url.appending(path: "missing.txt")
    await #expect(throws: ArchiveError.self) { try await service.zip([missing], into: folder.url) }
    await #expect(throws: ArchiveError.nothingToArchive) {
      try await service.zip([], into: folder.url)
    }
    #expect(try folder.names().isEmpty)
  }

  @Test func cancellingTerminatesTheTool() async throws {
    let clock = ContinuousClock()
    let start = clock.now
    let task = Task { [folder] in
      try await CommandLineTool.run("/bin/sleep", ["30"], in: folder.url)
    }
    try await Task.sleep(for: .milliseconds(200))
    task.cancel()

    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(clock.now - start < .seconds(15))
  }

  @Test func cancelledTaskNeverStartsTheTool() async throws {
    let task = Task { [folder] in
      while !Task.isCancelled { await Task.yield() }
      return try await CommandLineTool.run("/usr/bin/touch", ["started"], in: folder.url)
    }
    task.cancel()
    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(try folder.names().isEmpty)
  }

  #if canImport(Darwin)
    @Test func extractedFilesStayQuarantined() async throws {
      let file = try folder.file("in/a.txt")
      try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: file.path)
      let archive = try await service.zip([folder.url.appending(path: "in")], into: folder.url)
      let mark = Array("0081;00000000;Safari;".utf8)
      try Quarantine.set(mark, on: archive)

      let result = try await service.unzip(archive)
      let extracted = result.appending(path: "a.txt")
      #expect(Quarantine.value(of: result) == Quarantine.value(of: archive))
      #expect(Quarantine.value(of: extracted) == Quarantine.value(of: archive))
      let attributes = try FileManager.default.attributesOfItem(atPath: extracted.path)
      #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o444)

      let link = folder.url.appending(path: "link.zip")
      try FileManager.default.createSymbolicLink(at: link, withDestinationURL: archive)
      let resultOfLink = try await service.unzip(link)
      #expect(Quarantine.value(of: resultOfLink) == Quarantine.value(of: archive))

      let cleanArchive = try await service.zip(
        [folder.url.appending(path: "in")], into: folder.url)
      let quarantinedLink = folder.url.appending(path: "quarantined-link.zip")
      try FileManager.default.createSymbolicLink(
        at: quarantinedLink, withDestinationURL: cleanArchive)
      try Quarantine.set(mark, on: quarantinedLink)
      let resultOfQuarantinedLink = try await service.unzip(quarantinedLink)
      #expect(
        Quarantine.value(of: resultOfQuarantinedLink) == Quarantine.value(of: quarantinedLink))
    }
  #endif
}
