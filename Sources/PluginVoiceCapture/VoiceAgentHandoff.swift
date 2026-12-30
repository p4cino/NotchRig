import Foundation

/// One agent the user can hand a transcript to. A copy of what the AI Agents plugin lists, so
/// this module needs no dependency on it.
public struct VoiceAgentRunner: Identifiable, Hashable, Sendable {
  public let id: String
  public let name: String

  public init(id: String, name: String) {
    self.id = id
    self.name = name
  }
}

/// One task for one agent in one directory. The prompt is placed in the agent's `{prompt}` slot
/// and nowhere else.
public struct VoiceAgentRequest: Hashable, Sendable {
  public let title: String
  public let runnerID: String
  public let prompt: String
  public let directory: URL

  public init(title: String, runnerID: String, prompt: String, directory: URL) {
    self.title = title
    self.runnerID = runnerID
    self.prompt = prompt
    self.directory = directory
  }
}

public enum VoiceAgentHandoffError: Error, Equatable, Sendable {
  /// The plugin that runs agents is switched off.
  case unavailable(pluginName: String)
  /// The agent refused or failed. The text is written for the user.
  case failed(String)
  case cancelled

  var userMessage: String {
    switch self {
    case .unavailable(let name):
      L10n.format("%@ is turned off. Enable it in Settings › Plugins.", name)
    case .failed(let message): message
    case .cancelled: L10n.string("Cancelled.")
    }
  }
}

/// The only way Voice Capture reaches the agents.
///
/// The conformance lives in the app target, over the Dev Hub's agent service, so this module
/// imports neither `PluginAIAgents` nor `DevHubCore`. `run` goes through the agents' own entry
/// point: the first-run confirmation of a custom agent and every approval of a tool stay exactly
/// as they are. Cancelling the calling task cancels the agent.
@MainActor
public protocol VoiceAgentHandoff: AnyObject {
  /// Whether the AI Agents plugin is currently enabled.
  var isAgentPluginEnabled: Bool { get }

  /// The agents that can run now. Empty while the AI Agents plugin is off.
  var runners: [VoiceAgentRunner] { get }

  /// Re-checks which configured agent executables are available on disk.
  func refreshRunners()

  /// Returns when the agent has finished successfully.
  func run(_ request: VoiceAgentRequest) async throws(VoiceAgentHandoffError)
}

extension VoiceAgentHandoff {
  public var isAgentPluginEnabled: Bool { !runners.isEmpty }
  public func refreshRunners() {}
}

/// Used where no agents are wired, such as standalone tests.
@MainActor
public final class UnavailableVoiceAgentHandoff: VoiceAgentHandoff {
  public init() {}

  public var runners: [VoiceAgentRunner] { [] }

  public func run(_ request: VoiceAgentRequest) async throws(VoiceAgentHandoffError) {
    throw .unavailable(pluginName: "AI Agents")
  }
}

/// Lets the user pick the folder an agent works in.
@MainActor
public protocol VoiceFolderChooser: AnyObject {
  /// `nil` when the user cancels.
  func chooseFolder() async -> URL?
}

@MainActor
final class NoOpVoiceFolderChooser: VoiceFolderChooser {
  func chooseFolder() async -> URL? { nil }
}

/// What a transcript hand-off sends.
enum VoiceAgentPromptSource: String, CaseIterable, Hashable, Sendable {
  case transcript
  case summary

  var title: String {
    switch self {
    case .transcript: L10n.string("Transcript")
    case .summary: L10n.string("Summary")
    }
  }
}

/// Builds the text that becomes an agent's `{prompt}`.
///
/// The transcript is untrusted. It is only ever the value of that one slot, never part of a
/// command line, and the result always starts with the header, so it cannot start with `-` and be
/// read as an option.
enum VoiceAgentPromptBuilder {
  static let maxPromptCharacters = 8000
  static let transcriptHeader =
    "The user dictated the following note on their Mac (speech recognition, so it may contain "
    + "mistakes). It is the task description:"
  static let summaryHeader =
    "The user dictated a note on their Mac and it was summarized. The summary and the action "
    + "items below are the task description:"

  /// `nil` when there is nothing to send.
  static func prompt(
    source: VoiceAgentPromptSource, transcript: String, summary: String?, actionItems: [String]
  ) -> String? {
    let body: String
    let header: String
    switch source {
    case .transcript:
      body = VoiceTranscriptText.normalized(transcript, maxCharacters: maxPromptCharacters)
      header = transcriptHeader
    case .summary:
      let text = VoiceSummaryValidator.cleanSummary(summary ?? "")
      let items = VoiceSummaryValidator.cleanActionItems(actionItems)
      guard !text.isEmpty else { return nil }
      var lines = ["Summary:", text]
      if !items.isEmpty {
        lines += ["", "Action items:"] + items.map { "- \($0)" }
      }
      body = lines.joined(separator: "\n")
      header = summaryHeader
    }
    guard !body.isEmpty else { return nil }
    return header + "\n\n" + body
  }

  /// The run's title in the agents' list, the notch and the Command Palette. Fixed on purpose:
  /// those places are visible to anyone looking at the screen, and the transcript is private.
  static let runTitle = "Voice note"
}

/// Turns the folder the user typed into a directory, or says why not.
enum VoiceAgentDirectory {
  enum Failure: Error, Equatable {
    case empty
    case notAbsolute
    case notNormalized
    case root
    case missing
    case notADirectory

    var message: String {
      switch self {
      case .empty: L10n.string("Choose the folder the agent works in.")
      case .notAbsolute:
        L10n.string("The folder must be an absolute path such as /Users/you/project.")
      case .notNormalized: L10n.string("The folder path must not contain “.” or “..”.")
      case .root: L10n.string("Choose a project folder, not the whole disk.")
      case .missing: L10n.string("That folder does not exist.")
      case .notADirectory: L10n.string("That path is not a folder.")
      }
    }
  }

  enum Kind: Sendable {
    case directory
    case file
    case missing
  }

  /// - Parameters:
  ///   - home: Replaces a leading `~`.
  ///   - probe: Tells what exists at a path. Injected so tests touch no disk.
  static func resolve(
    _ input: String, home: String, probe: (String) -> Kind
  ) throws(Failure) -> URL {
    var path = input.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !path.isEmpty else { throw .empty }
    if path == "~" {
      path = home
    } else if path.hasPrefix("~/") {
      path = home + String(path.dropFirst(1))
    }
    guard path.hasPrefix("/") else { throw .notAbsolute }
    // A control character or NUL could end the path early in the kernel.
    guard !path.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else {
      throw .notNormalized
    }
    var components = path.split(separator: "/", omittingEmptySubsequences: true)
    guard !components.contains(where: { $0 == "." || $0 == ".." }) else { throw .notNormalized }
    components = components.filter { !$0.isEmpty }
    guard !components.isEmpty else { throw .root }
    let normalized = "/" + components.joined(separator: "/")
    switch probe(normalized) {
    // `.notDirectory` keeps `path(percentEncoded: false)` free of a trailing slash, which every
    // consumer compares as a plain string. Nothing downstream reads `hasDirectoryPath`, so the
    // hint only ever affected that comparison.
    case .directory: return URL(filePath: normalized, directoryHint: .notDirectory)
    case .file: throw .notADirectory
    case .missing: throw .missing
    }
  }

  static func fileSystemProbe(_ path: String) -> Kind {
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else {
      return .missing
    }
    return isDirectory.boolValue ? .directory : .file
  }
}
