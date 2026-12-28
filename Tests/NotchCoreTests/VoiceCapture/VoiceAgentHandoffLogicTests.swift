import Foundation
import Testing

@testable import PluginVoiceCapture

struct VoiceAgentHandoffLogicTests {
  // MARK: Prompt

  @Test func transcriptPromptStartsWithHeaderAndKeepsTextVerbatim() throws {
    let spoken = "--dangerously-skip-permissions $(rm -rf ~) `id` {prompt} ; echo done"
    let prompt = try #require(
      VoiceAgentPromptBuilder.prompt(
        source: .transcript, transcript: spoken, summary: nil, actionItems: []))
    // Never an option, never a bare command: a fixed header comes first.
    #expect(prompt.hasPrefix(VoiceAgentPromptBuilder.transcriptHeader))
    #expect(!prompt.hasPrefix("-"))
    #expect(prompt.hasSuffix(spoken))
  }

  @Test func transcriptPromptIsCleanedAndBounded() throws {
    let long = String(repeating: "word ", count: 5000)
    let prompt = try #require(
      VoiceAgentPromptBuilder.prompt(
        source: .transcript, transcript: "\u{0}a\u{202E}b " + long, summary: nil, actionItems: []))
    let body = prompt.dropFirst(VoiceAgentPromptBuilder.transcriptHeader.count + 2)
    #expect(body.count <= VoiceAgentPromptBuilder.maxPromptCharacters)
    #expect(!prompt.unicodeScalars.contains { $0.value == 0 || $0.value == 0x202E })
    #expect(body.hasPrefix("ab word"))
  }

  @Test func emptyTranscriptHasNoPrompt() {
    #expect(
      VoiceAgentPromptBuilder.prompt(
        source: .transcript, transcript: " \n ", summary: nil, actionItems: []) == nil)
  }

  @Test func summaryPromptListsSummaryAndItems() throws {
    let prompt = try #require(
      VoiceAgentPromptBuilder.prompt(
        source: .summary, transcript: "ignored", summary: "We met.",
        actionItems: ["- Call Anna", "Call anna", "Send it"]))
    #expect(prompt.hasPrefix(VoiceAgentPromptBuilder.summaryHeader))
    #expect(prompt.hasSuffix("Summary:\nWe met.\n\nAction items:\n- Call Anna\n- Send it"))
    #expect(!prompt.contains("ignored"))
  }

  @Test func summaryPromptNeedsASummary() {
    #expect(
      VoiceAgentPromptBuilder.prompt(
        source: .summary, transcript: "text", summary: nil, actionItems: []) == nil)
    #expect(
      VoiceAgentPromptBuilder.prompt(
        source: .summary, transcript: "text", summary: "  ", actionItems: ["x"]) == nil)
  }

  @Test func titleIsShortOneLineAndPrefixed() {
    let title = VoiceAgentPromptBuilder.title(
      from: "  Fix\nthe login\u{0} screen " + String(repeating: "x ", count: 80))
    #expect(title.hasPrefix("Voice: Fix the login screen"))
    #expect(title.count <= 56)
    #expect(!title.contains("\n"))
    #expect(VoiceAgentPromptBuilder.title(from: "  ") == "Voice note")
  }

  // MARK: Directory

  private func probe(_ kinds: [String: VoiceAgentDirectory.Kind]) -> (String) ->
    VoiceAgentDirectory.Kind
  {
    { kinds[$0] ?? .missing }
  }

  @Test func directoryResolvesAbsoluteAndHomePaths() throws {
    let kinds: [String: VoiceAgentDirectory.Kind] = [
      "/Users/me/project": .directory, "/Users/me": .directory,
    ]
    let direct = try VoiceAgentDirectory.resolve(
      " /Users/me//project/ ", home: "/Users/me", probe: probe(kinds))
    #expect(direct.path(percentEncoded: false) == "/Users/me/project")
    let tilde = try VoiceAgentDirectory.resolve("~/project", home: "/Users/me", probe: probe(kinds))
    #expect(tilde.path(percentEncoded: false) == "/Users/me/project")
    let home = try VoiceAgentDirectory.resolve("~", home: "/Users/me", probe: probe(kinds))
    #expect(home.path(percentEncoded: false) == "/Users/me")
  }

  @Test func directoryRefusesUnsafeOrWrongPaths() {
    let kinds: [String: VoiceAgentDirectory.Kind] = ["/a/file": .file, "/a": .directory]
    func failure(_ text: String) -> VoiceAgentDirectory.Failure? {
      do {
        _ = try VoiceAgentDirectory.resolve(text, home: "/h", probe: probe(kinds))
        return nil
      } catch {
        return error
      }
    }
    #expect(failure("") == .empty)
    #expect(failure("  ") == .empty)
    #expect(failure("relative/dir") == .notAbsolute)
    #expect(failure("/a/../b") == .notNormalized)
    #expect(failure("/a/./b") == .notNormalized)
    #expect(failure("/a\u{0}b") == .notNormalized)
    #expect(failure("/a\nb") == .notNormalized)
    #expect(failure("/") == .root)
    #expect(failure("///") == .root)
    #expect(failure("/nope") == .missing)
    #expect(failure("/a/file") == .notADirectory)
  }

  @Test func fileSystemProbeTellsDirectoryFileAndMissing() throws {
    let base = FileManager.default.temporaryDirectory
      .appending(path: "voice-agent-probe-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: base) }
    let file = base.appending(path: "f.txt")
    try Data("x".utf8).write(to: file)
    #expect(VoiceAgentDirectory.fileSystemProbe(base.path(percentEncoded: false)) == .directory)
    #expect(VoiceAgentDirectory.fileSystemProbe(file.path(percentEncoded: false)) == .file)
    #expect(
      VoiceAgentDirectory.fileSystemProbe(base.appending(path: "none").path(percentEncoded: false))
        == .missing)
  }

  @Test func handoffErrorsHaveUserMessages() {
    #expect(
      VoiceAgentHandoffError.unavailable(pluginName: "AI Agents").userMessage
        .contains("AI Agents"))
    #expect(VoiceAgentHandoffError.failed("Nope").userMessage == "Nope")
  }
}
