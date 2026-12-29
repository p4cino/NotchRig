import Foundation
import NotchTestSupport
import Testing

@testable import NotchCore

@Suite("ExternalPluginSHA256")
struct ExternalPluginSHA256Tests {
  @Test(
    "Matches FIPS 180-4 known-answer vectors including block boundaries",
    arguments: [
      (
        Data(),
        "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
      ),
      (
        Data("abc".utf8),
        "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
      ),
      (
        Data(repeating: 0x61, count: 55),
        "9f4390f8d30c2dd92ec9f095b65e2b9ae9b0a925a5258e241c9f1e910f734318"
      ),
      (
        Data(repeating: 0x61, count: 56),
        "b35439a4ac6f0948b6d6f9e3c6af0f5f590ce20f1bde7090ef7970686ec6738a"
      ),
      (
        Data(repeating: 0x61, count: 63),
        "7d3e74a05d7db15bce4ad9ec0658ea98e3f06eeecf16b4c6fff2da457ddc2f34"
      ),
      (
        Data(repeating: 0x61, count: 64),
        "ffe054fe7ae0cb6dc65c3af9b61d5209f439851db43d0ba5997337df154668eb"
      ),
    ]
  )
  func knownAnswerVectors(_ input: Data, expected: String) {
    #expect(ExternalPluginSHA256.hexDigest(of: input) == expected)
  }

  @Test("File descriptor hashing matches in-memory digest")
  func fileDescriptorMatchesData() throws {
    let folder = try TemporaryFolder()
    let payload = "notch-hub-sha256-fd-test"
    let url = try folder.file("sample.bin", payload)
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    let fromFD = try ExternalPluginSHA256.hexDigest(ofFileDescriptor: handle.fileDescriptor)
    #expect(fromFD == ExternalPluginSHA256.hexDigest(of: Data(payload.utf8)))
  }
}
