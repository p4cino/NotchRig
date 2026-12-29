#if os(macOS)
  import Foundation
  import NotchTestSupport
  import Testing

  @testable import PluginAIQuota

  /// Real files, but only inside a temporary folder that disappears with the test.
  struct FileRolloutSourceTests {
    private let source = FileRolloutSource()

    private func line(_ percent: Int) -> String {
      #"{"timestamp":"2026-12-23T10:00:00Z","payload":{"rate_limits":{"primary":{"used_percent":\#(percent),"window_minutes":300}}}}"#
    }

    @Test func readsOnlyRolloutFilesAndNeverTheCredentialsNextToThem() async throws {
      let folder = try TemporaryFolder()
      try folder.write(line(11) + "\n", to: "2026/12/23/rollout-2026-12-23T10-00-00-abc.jsonl")
      try folder.write(#"{"OPENAI_API_KEY":"sk-TOPSECRET"}"#, to: "auth.json")
      try folder.write("sk-TOPSECRET", to: "2026/12/23/notes.txt")
      try folder.write("sk-TOPSECRET", to: "2026/12/23/rollout-wrong-extension.txt")
      try folder.write("sk-TOPSECRET", to: ".hidden/rollout-hidden.jsonl")

      let tails = try await source.recentTails(in: folder.path(""), limit: 5)
      #expect(tails.count == 1)
      #expect(tails.first?.text.contains("used_percent\":11") == true)
      #expect(!tails.contains { $0.text.contains("TOPSECRET") })
    }

    @Test func doesNotFollowSymbolicLinksInsideTheFolder() async throws {
      let outside = try TemporaryFolder()
      try outside.write("sk-TOPSECRET\n", to: "rollout-outside.jsonl")
      let folder = try TemporaryFolder()
      try folder.write(line(7) + "\n", to: "rollout-real.jsonl")
      try FileManager.default.createSymbolicLink(
        at: folder.url.appending(path: "rollout-link.jsonl"),
        withDestinationURL: outside.url.appending(path: "rollout-outside.jsonl"))
      try FileManager.default.createSymbolicLink(
        at: folder.url.appending(path: "linked-dir"), withDestinationURL: outside.url)

      let tails = try await source.recentTails(in: folder.path(""), limit: 5)
      #expect(tails.count == 1)
      #expect(!tails.contains { $0.text.contains("TOPSECRET") })
    }

    @Test func theFolderItselfMayBeASymbolicLink() async throws {
      let real = try TemporaryFolder()
      try real.write(line(9) + "\n", to: "rollout-a.jsonl")
      let holder = try TemporaryFolder()
      try FileManager.default.createSymbolicLink(
        at: holder.url.appending(path: "sessions"), withDestinationURL: real.url)

      let tails = try await source.recentTails(in: holder.path("sessions"), limit: 5)
      #expect(tails.count == 1)
    }

    @Test func picksTheMostRecentlyWrittenFilesNotJustTheNewestNames() async throws {
      let folder = try TemporaryFolder()
      // A long session started days ago keeps writing to an old file name.
      try folder.write(line(1) + "\n", to: "2026/12/01/rollout-2026-12-01T09-00-00-a.jsonl")
      try folder.write(line(2) + "\n", to: "2026/12/20/rollout-2026-12-20T09-00-00-b.jsonl")
      try FileManager.default.setAttributes(
        [.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)],
        ofItemAtPath: folder.path("2026/12/20/rollout-2026-12-20T09-00-00-b.jsonl"))
      try FileManager.default.setAttributes(
        [.modificationDate: Date(timeIntervalSince1970: 1_790_000_000)],
        ofItemAtPath: folder.path("2026/12/01/rollout-2026-12-01T09-00-00-a.jsonl"))

      let tails = try await source.recentTails(in: folder.path(""), limit: 1)
      #expect(tails.first?.text.contains("used_percent\":1,") == true)
    }

    @Test func readsOnlyTheEndOfAHugeFileStartingAtALineBoundary() async throws {
      let folder = try TemporaryFolder()
      let filler = String(repeating: "x", count: 1000)
      let body =
        (0..<(RolloutLimits.tailBytes / 500)).map { #"{"filler":"\#(filler)","n":\#($0)}"# }
        .joined(separator: "\n") + "\n" + line(64) + "\n"
      try folder.write(body, to: "rollout-big.jsonl")
      #expect(body.utf8.count > RolloutLimits.tailBytes * 2)

      let tail = try #require(
        try await source.recentTails(in: folder.path(""), limit: 1).first?.text)
      #expect(tail.utf8.count <= RolloutLimits.tailBytes)
      #expect(tail.hasPrefix(#"{"filler""#))
      #expect(
        RolloutParser.latestLimits(in: tail, modifiedAt: Date())?.windows.first?.percent == 64)
    }

    @Test func refusesTheRootAndTheHomeFolder() async throws {
      for path in ["/", NSHomeDirectory()] {
        await #expect(throws: QuotaError.self) {
          try await source.recentTails(in: path, limit: 5)
        }
      }
    }

    @Test func reportsMissingFoldersAndFoldersWithoutSessions() async throws {
      await #expect(throws: QuotaError.noData("The Codex log folder does not exist.")) {
        try await source.recentTails(in: "/nonexistent-\(UUID().uuidString)", limit: 5)
      }
      let empty = try TemporaryFolder()
      try empty.write("x", to: "auth.json")
      await #expect(throws: QuotaError.noData("No Codex session files found in that folder.")) {
        try await source.recentTails(in: empty.path(""), limit: 5)
      }
    }

    @Test func aRegularFileIsNotAFolder() async throws {
      let folder = try TemporaryFolder()
      try folder.write("x", to: "file.txt")
      await #expect(throws: QuotaError.noData("The Codex log folder does not exist.")) {
        try await source.recentTails(in: folder.path("file.txt"), limit: 5)
      }
    }

    @Test func doesNotWalkDeeperThanTheSessionLayout() async throws {
      let folder = try TemporaryFolder()
      try folder.write(line(3) + "\n", to: "a/b/c/d/e/rollout-too-deep.jsonl")
      await #expect(throws: QuotaError.self) {
        try await source.recentTails(in: folder.path(""), limit: 5)
      }
    }
  }
#endif
