import Foundation
import NotchTestSupport
import Testing

@testable import PluginDownloadsActivity

struct DiskDownloadsReaderTests {
  private let folder: TemporaryFolder
  private let reader: DiskDownloadsReader

  init() throws {
    folder = try TemporaryFolder()
    reader = DiskDownloadsReader(url: folder.url)
  }

  private func entry(_ name: String) throws -> FolderEntry {
    try #require(reader.read(only: nil).first { $0.name == name })
  }

  private func safariBundle(
    _ name: String, data: String?, plist: [String: Any]?, rawPlist: Data? = nil
  ) throws {
    try FileManager.default.createDirectory(
      at: folder.url.appending(path: name), withIntermediateDirectories: true)
    if let data { try folder.file("\(name)/payload.bin", data) }
    if let rawPlist {
      try rawPlist.write(to: folder.url.appending(path: "\(name)/Info.plist"))
    } else if let plist {
      let data = try PropertyListSerialization.data(
        fromPropertyList: plist, format: .xml, options: 0)
      try data.write(to: folder.url.appending(path: "\(name)/Info.plist"))
    }
  }

  @Test func plainPartialFilesReportOnlyTheirSize() throws {
    try folder.file("a.pdf.crdownload", "12345")
    try folder.file("b.pdf.part", "12")
    try folder.file("c.pdf.partial", "")
    #expect(try entry("a.pdf.crdownload").size == 5)
    #expect(try entry("a.pdf.crdownload").expectedSize == nil)
    #expect(try entry("b.pdf.part").size == 2)
    #expect(try entry("c.pdf.partial").size == 0)
  }

  @Test func aSafariBundleReportsTheDataFileAndTheExpectedSize() throws {
    try safariBundle(
      "movie.mp4.download", data: "0123456789",
      plist: [
        DiskDownloadsReader.expectedSizeKey: 40,
        DiskDownloadsReader.receivedSizeKey: 3,
        "DownloadEntryURL": "https://example.com/secret-path",
      ])
    let bundle = try entry("movie.mp4.download")
    #expect(bundle.isDirectory)
    // The data file is fresher than the plist.
    #expect(bundle.size == 10)
    #expect(bundle.expectedSize == 40)
  }

  @Test func theBundlesDateIsTheDataFilesDate() throws {
    try safariBundle("a.zip.download", data: "x", plist: nil)
    let payload = folder.url.appending(path: "a.zip.download/payload.bin")
    let date = Date(timeIntervalSince1970: 1_700_000_000)
    try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: payload.path)
    #expect(try entry("a.zip.download").modified == date)
  }

  @Test func theReceivedSizeIsCappedAtTheExpectedOne() throws {
    try safariBundle(
      "a.zip.download", data: "0123456789", plist: [DiskDownloadsReader.expectedSizeKey: 4])
    #expect(try entry("a.zip.download").size == 4)
  }

  @Test func aBundleWithoutADataFileFallsBackToTheBytesSoFar() throws {
    try safariBundle(
      "a.zip.download", data: nil,
      plist: [DiskDownloadsReader.receivedSizeKey: 77, DiskDownloadsReader.expectedSizeKey: 100])
    let bundle = try entry("a.zip.download")
    #expect(bundle.size == 77)
    #expect(bundle.expectedSize == 100)
  }

  @Test func aBundleWithoutAPlistHasNoExpectedSize() throws {
    try safariBundle("a.zip.download", data: "abc", plist: nil)
    let bundle = try entry("a.zip.download")
    #expect(bundle.size == 3)
    #expect(bundle.expectedSize == nil)
  }

  @Test func anUnreadablePlistIsIgnored() throws {
    try safariBundle("a.zip.download", data: "abc", plist: nil, rawPlist: Data("not a plist".utf8))
    #expect(try entry("a.zip.download").expectedSize == nil)
  }

  @Test func anOversizedPlistIsNotRead() throws {
    let padding = String(repeating: "x", count: DiskDownloadsReader.maxPlistBytes)
    try safariBundle(
      "a.zip.download", data: "abc",
      plist: [DiskDownloadsReader.expectedSizeKey: 100, "padding": padding])
    #expect(try entry("a.zip.download").expectedSize == nil)
  }

  @Test func aBundleThatIsAFileIsAPlainPartial() throws {
    try folder.file("a.zip.download", "abcd")
    let file = try entry("a.zip.download")
    #expect(!file.isDirectory)
    #expect(file.size == 4)
  }

  @Test func hiddenFilesAreSkipped() throws {
    try folder.file(".DS_Store", "x")
    try folder.file(".hidden.crdownload", "x")
    try folder.file("visible.txt", "x")
    #expect(try reader.read(only: nil).map(\.name) == ["visible.txt"])
    #expect(try reader.read(only: [".DS_Store", "visible.txt"]).map(\.name) == ["visible.txt"])
  }

  @Test func readingNamedEntriesLeavesOutThoseThatVanished() throws {
    try folder.file("a.pdf.crdownload", "123")
    let entries = try reader.read(only: ["a.pdf.crdownload", "gone.pdf.crdownload"])
    #expect(entries.map(\.name) == ["a.pdf.crdownload"])
  }

  @Test func finalFilesCarrySizeAndDate() throws {
    try folder.file("done.pdf", "1234567")
    let done = try entry("done.pdf")
    #expect(done.size == 7)
    #expect(done.modified != nil)
    #expect(!done.isDirectory)
  }

  @Test func aMissingFolderIsReportedAsMissing() throws {
    let missing = DiskDownloadsReader(url: folder.url.appending(path: "nope"))
    #expect(throws: DownloadsFolderError.missing) { try missing.read(only: nil) }
    #expect(missing.requestAccess() == .missing)
  }

  @Test func aFolderMacOSRefusesIsReportedAsDenied() throws {
    try folder.file("locked/x", "1")
    let locked = folder.url.appending(path: "locked")
    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
    defer {
      try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
    }
    // Root can read it anyway.
    try #require(geteuid() != 0)
    let reader = DiskDownloadsReader(url: locked)
    #expect(throws: DownloadsFolderError.accessDenied) { try reader.read(only: nil) }
    #expect(reader.requestAccess() == .denied)
  }

  @Test func theFirstAccessIsGrantedForAReadableFolder() {
    #expect(reader.requestAccess() == .granted)
  }

  @Test func existsLooksAtTheDisk() throws {
    try folder.file("here.pdf", "1")
    #expect(reader.exists("here.pdf"))
    #expect(!reader.exists("gone.pdf"))
  }

  @Test(arguments: [
    (NSPOSIXErrorDomain, Int(EPERM), DownloadsFolderError.accessDenied),
    (NSPOSIXErrorDomain, Int(EACCES), .accessDenied),
    (NSCocoaErrorDomain, NSFileReadNoPermissionError, .accessDenied),
    (NSPOSIXErrorDomain, Int(ENOENT), .missing),
    (NSCocoaErrorDomain, NSFileReadNoSuchFileError, .missing),
    (NSPOSIXErrorDomain, Int(EIO), .failed),
    (NSCocoaErrorDomain, NSFileReadUnknownError, .failed),
  ])
  func classifiesErrors(domain: String, code: Int, expected: DownloadsFolderError) {
    #expect(DiskDownloadsReader.classify(NSError(domain: domain, code: code)) == expected)
    let wrapped = NSError(
      domain: NSCocoaErrorDomain, code: NSFileReadUnknownError,
      userInfo: [NSUnderlyingErrorKey: NSError(domain: domain, code: code)])
    #expect(DiskDownloadsReader.classify(wrapped) == expected)
  }
}
