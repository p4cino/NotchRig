import Foundation
import NotchTestSupport
import Testing

@testable import PluginLANShare

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif

@Suite("LANShareFileValidator")
struct LANShareFileValidatorTests {
  @Test("Opens regular file, reads in bounded chunks, and stops after close")
  func regularFileAndChunkedRead() throws {
    let folder = try TemporaryFolder()
    let payload = String(repeating: "0123456789ABCDEF", count: 100)  // 1600 bytes
    let fileURL = try folder.file("sample.txt", payload)

    let opener = SystemLANShareFileOpener()
    let handle = try opener.openPinnedRegularFile(at: fileURL)
    #expect(handle.displayName == "sample.txt")
    #expect(handle.byteCount == 1600)

    let first = try handle.readChunk(at: 0, maxBytes: 512)
    let second = try handle.readChunk(at: 512, maxBytes: 512)
    let third = try handle.readChunk(at: 1024, maxBytes: 1024)
    #expect(first.count == 512)
    #expect(second.count == 512)
    #expect(third.count == 576)
    #expect(String(decoding: first + second + third, as: UTF8.self) == payload)

    // Reading at or past byteCount yields empty Data.
    #expect(try handle.readChunk(at: 1600, maxBytes: 64).isEmpty)

    handle.close()
    #expect(handle.isClosed)
    #expect(throws: LANShareFileError.closed) {
      _ = try handle.readChunk(at: 0, maxBytes: 64)
    }
  }

  @Test("Allows 0-byte regular file")
  func emptyRegularFile() throws {
    let folder = try TemporaryFolder()
    let fileURL = try folder.file("empty.bin", "")

    let handle = try SystemLANShareFileOpener().openPinnedRegularFile(at: fileURL)
    defer { handle.close() }
    #expect(handle.byteCount == 0)
    #expect(try handle.readChunk(at: 0, maxBytes: 64).isEmpty)
  }

  @Test(
    "Rejects directories, symlinks, dangling symlinks, FIFOs without blocking, and non-file URLs")
  func rejectsNonRegularFiles() throws {
    let folder = try TemporaryFolder()
    let target = try folder.file("real.txt", "secret")
    let symlink = folder.url.appending(path: "link.txt")
    let dangling = folder.url.appending(path: "dangling.txt")
    let fifo = folder.url.appending(path: "pipe.fifo")
    let missing = folder.url.appending(path: "missing.txt")

    try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: target)
    try FileManager.default.createSymbolicLink(
      at: dangling,
      withDestinationURL: folder.url.appending(path: "nowhere.txt")
    )
    let fifoStatus = mkfifo(fifo.path(percentEncoded: false), 0o600)
    try #require(fifoStatus == 0)

    let opener = SystemLANShareFileOpener()
    #expect(throws: LANShareFileError.notRegularFile) {
      _ = try opener.openPinnedRegularFile(at: folder.url)
    }
    #expect(throws: LANShareFileError.symlinkRefused) {
      _ = try opener.openPinnedRegularFile(at: symlink)
    }
    #expect(throws: LANShareFileError.symlinkRefused) {
      _ = try opener.openPinnedRegularFile(at: dangling)
    }
    #expect(throws: LANShareFileError.notRegularFile) {
      _ = try opener.openPinnedRegularFile(at: fifo)
    }
    #expect(throws: LANShareFileError.notFound) {
      _ = try opener.openPinnedRegularFile(at: missing)
    }
    let remote = try #require(URL(string: "https://example.com/file.txt"))
    #expect(throws: LANShareFileError.notAFileURL) {
      _ = try opener.openPinnedRegularFile(at: remote)
    }
  }

  @Test("Detects truncated file before byteCount")
  func detectsTruncation() throws {
    let folder = try TemporaryFolder()
    let fileURL = try folder.file("shrink.bin", "0123456789")
    let handle = try SystemLANShareFileOpener().openPinnedRegularFile(at: fileURL)
    defer { handle.close() }

    try Data("012".utf8).write(to: fileURL)
    #expect(throws: LANShareFileError.truncated) {
      _ = try handle.readChunk(at: 0, maxBytes: 10)
    }
  }
}
