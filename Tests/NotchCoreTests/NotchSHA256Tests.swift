import Foundation
import NotchSHA256
import Synchronization
import Testing

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif

@Suite("NotchSHA256")
struct NotchSHA256Tests {
  @Test(
    "Matches NIST FIPS 180-4 vectors and block boundaries",
    arguments: [
      (
        "",
        "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
      ),
      (
        "abc",
        "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
      ),
      (
        "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq",
        "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1"
      ),
      (
        "abcdefghbcdefghicdefghijdefghijkefghijklfghijklmghijklmnhijklmno"
          + "ijklmnopjklmnopqklmnopqrlmnopqrsmnopqrstnopqrstu",
        "cf5b16a778af8380036ce59e7b0492370b249b11e8f07a51afac45037afee9d1"
      ),
      (
        String(repeating: "a", count: 55),
        "9f4390f8d30c2dd92ec9f095b65e2b9ae9b0a925a5258e241c9f1e910f734318"
      ),
      (
        String(repeating: "a", count: 56),
        "b35439a4ac6f0948b6d6f9e3c6af0f5f590ce20f1bde7090ef7970686ec6738a"
      ),
      (
        String(repeating: "a", count: 63),
        "7d3e74a05d7db15bce4ad9ec0658ea98e3f06eeecf16b4c6fff2da457ddc2f34"
      ),
      (
        String(repeating: "a", count: 64),
        "ffe054fe7ae0cb6dc65c3af9b61d5209f439851db43d0ba5997337df154668eb"
      ),
      (
        String(repeating: "a", count: 128),
        "6836cf13bac400e9105071cd6af47084dfacad4e5e302c94bfed24e013afb73e"
      ),
    ]
  )
  func nistVectors(input: String, expected: String) {
    let data = Data(input.utf8)
    let bytes = Array(input.utf8)
    #expect(NotchSHA256.hexDigest(input) == expected)
    #expect(NotchSHA256.hexDigest(data) == expected)
    #expect(NotchSHA256.hexDigest(bytes) == expected)
    #expect(NotchSHA256.digest(data) == NotchSHA256.digest(bytes))
    #expect(NotchSHA256.digestData(data) == Data(NotchSHA256.digest(bytes)))
    #expect(NotchSHA256.digest(bytes).count == 32)
  }

  @Test("Matches NIST vector for 1,000,000 'a' bytes when streamed in chunks")
  func oneMillionABytesStreamed() {
    let expected = "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0"
    let chunk = [UInt8](repeating: 0x61, count: 1000)
    var hasher = NotchSHA256Hasher()
    for _ in 0..<1000 {
      hasher.update(chunk)
    }
    let first = hasher.finalize()
    let second = hasher.finalize()
    #expect(first == second)
    let hex = first.map { String(format: "%02x", $0) }.joined()
    #expect(hex == expected)
  }

  @Test("Streaming updates split across 64-byte block boundaries match one-shot digest")
  func streamingAcrossBlockBoundaries() {
    let payload = Data((0..<300).map { UInt8($0 & 0xFF) })
    let expected = NotchSHA256.digest(payload)

    for chunkSize in [1, 7, 31, 55, 56, 63, 64, 65, 127] {
      var hasher = NotchSHA256Hasher()
      hasher.update(Data())
      var offset = 0
      while offset < payload.count {
        let end = min(offset + chunkSize, payload.count)
        let slice = payload[
          payload.index(
            payload.startIndex, offsetBy: offset)..<payload.index(
              payload.startIndex, offsetBy: end)]
        hasher.update(Data(slice))
        offset = end
      }
      #expect(hasher.finalize() == expected)
    }

    var rawHasher = NotchSHA256Hasher()
    payload.withUnsafeBytes { rawHasher.update($0) }
    #expect(rawHasher.finalize() == expected)
  }

  @Test("fileHexDigest(at:) matches in-memory digest for empty and multi-chunk files")
  func fileHexDigestAtURL() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }

    let emptyURL = dir.appendingPathComponent("empty.bin")
    try Data().write(to: emptyURL)
    #expect(
      try NotchSHA256.fileHexDigest(at: emptyURL)
        == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
    )

    let largePayload = Data((0..<150_000).map { UInt8($0 % 251) })
    let largeURL = dir.appendingPathComponent("large.bin")
    try largePayload.write(to: largeURL)
    let expected = NotchSHA256.hexDigest(largePayload)
    #expect(try NotchSHA256.fileHexDigest(at: largeURL) == expected)
    #expect(try NotchSHA256.fileHexDigest(at: largeURL, maxBytes: 150_000) == expected)
    #expect(throws: NotchSHA256Error.fileTooLarge(150_000)) {
      _ = try NotchSHA256.fileHexDigest(at: largeURL, maxBytes: 100_000)
    }

    let missingURL = dir.appendingPathComponent("missing.bin")
    do {
      _ = try NotchSHA256.fileHexDigest(at: missingURL)
      Issue.record("Expected missing file to throw unreadableFile")
    } catch NotchSHA256Error.unreadableFile {
      // Expected.
    }
  }

  @Test("fileHexDigest(fileDescriptor:) streams safely without closing or seeking fd")
  func fileHexDigestFromFileDescriptor() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }

    let payload = Data((0..<150_000).map { UInt8(($0 * 13) & 0xFF) })
    let fileURL = dir.appendingPathComponent("fd.bin")
    try payload.write(to: fileURL)

    let fd = open(fileURL.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
    #expect(fd >= 0)
    defer { close(fd) }

    // Advance descriptor offset first; pread must still hash from byte 0 and leave offset intact.
    #expect(lseek(fd, 42, SEEK_SET) == 42)
    let expected = NotchSHA256.hexDigest(payload)
    #expect(try NotchSHA256.fileHexDigest(fileDescriptor: fd) == expected)
    #expect(lseek(fd, 0, SEEK_CUR) == 42)

    let (hex, bytesRead) = try NotchSHA256.fileHexDigest(
      fileDescriptor: fd, maxBytes: Int64(payload.count))
    #expect(bytesRead == Int64(payload.count))
    #expect(hex == expected)

    #expect(throws: NotchSHA256Error.fileTooLarge(Int64(NotchSHA256.chunkSize))) {
      _ = try NotchSHA256.fileHexDigest(fileDescriptor: fd, maxBytes: 100)
    }

    let cancelAfterFirstChunk = Mutex(false)
    #expect(throws: NotchSHA256Error.cancelled) {
      _ = try NotchSHA256.fileHexDigest(
        fileDescriptor: fd,
        maxBytes: Int64(payload.count),
        isCancelled: {
          cancelAfterFirstChunk.withLock { seen in
            if seen { return true }
            seen = true
            return false
          }
        }
      )
    }

    do {
      _ = try NotchSHA256.fileHexDigest(fileDescriptor: -1)
      Issue.record("Expected invalid file descriptor to throw unreadableFile")
    } catch NotchSHA256Error.unreadableFile {
      // Expected.
    }
  }

  private func makeTempDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory
      .appendingPathComponent("notch-sha256-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
  }
}
