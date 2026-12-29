import DevHubCore
import Foundation

/// An OpenSpec change on disk.
struct ChangeProposal: Hashable, Sendable {
  let name: String
  /// The planning documents as one Markdown text, for review in the notch.
  let document: String
  let hasOpenTasks: Bool
}

enum OpenSpecError: UserFacingError, Hashable, Sendable {
  case unsupportedVersion(String)
  case missingProposal(String)

  var description: String {
    switch self {
    case .unsupportedVersion(let version):
      L10n.format("OpenSpec 2.4 or later is required, but “%@” is installed.", version)
    case .missingProposal(let name):
      L10n.format("The agent finished without creating the OpenSpec change “%@”.", name)
    }
  }
}

/// Sets up OpenSpec in a worktree and turns a workflow mode into agent runs.
struct OpenSpecOrchestrator: Sendable {
  enum Stage: Hashable, Sendable {
    case propose
    case apply
  }

  static let initArguments = ["init", "--tools", "claude,cursor,antigravity"]
  private static let minimumVersion = [2, 4]
  /// Order of the documents in a review.
  private static let documents = ["proposal.md", "design.md", "tasks.md"]
  private static let maximumDocumentLength = 100_000

  let tools: ToolEnvironment
  let processes: any ProcessRunning

  static func stages(for mode: WorkflowMode) -> [Stage] {
    switch mode {
    case .propose: [.propose]
    case .proposeAndApply: [.propose, .apply]
    }
  }

  /// Lowercase and starting with a letter, as OpenSpec requires. Derived from the branch rather
  /// than the ticket's title, so it stays the same when the ticket is renamed.
  static func changeName(for worktree: Worktree) -> String {
    let name = worktree.branch.rawValue.lowercased().dropFirst("feat/".count)
    return name.split { !$0.isLetter && !$0.isNumber }.joined(separator: "-")
  }

  /// Runs `openspec init`, which is safe to repeat.
  func initialize(in worktree: Worktree) async throws {
    let version = try await openSpec(["--version"], in: worktree)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard Self.isSupported(version) else { throw OpenSpecError.unsupportedVersion(version) }
    _ = try await openSpec(Self.initArguments, in: worktree)
  }

  static func isSupported(_ version: String) -> Bool {
    let numbers = version.split(separator: ".").prefix(2).compactMap { Int($0) }
    return numbers.count == 2 && !numbers.lexicographicallyPrecedes(minimumVersion)
  }

  /// Finds the change the agent created. Falls back to the only open change, because agents do
  /// not always keep to the requested name.
  func proposal(in worktree: Worktree) async throws -> ChangeProposal? {
    let changes = worktree.directory.appending(path: "openspec/changes")
    guard WorktreeSetup.contains(worktree.directory, changes, strictly: true) else { return nil }
    let expected = Self.changeName(for: worktree)
    let items = try? FileManager.default.contentsOfDirectory(
      at: changes, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])
    let names = (items ?? [])
      .filter { url in
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        return values?.isDirectory == true && values?.isSymbolicLink != true
      }
      .map(\.lastPathComponent)
      // The name ends up in a prompt and in a path.
      .filter { $0 != "archive" && Self.isChangeName($0) }
    guard let name = names.contains(expected) ? expected : names.count == 1 ? names.first : nil
    else { return nil }

    let changeFolder = changes.appending(path: name)
    let contents = Self.documents.compactMap { file -> (String, String)? in
      let url = changeFolder.appending(path: file)
      return Self.readDocument(at: url, inside: worktree.directory).map { (file, $0) }
    }
    guard contents.contains(where: { $0.0 == "proposal.md" }) else { return nil }
    let tasks = contents.first { $0.0 == "tasks.md" }?.1 ?? ""
    return ChangeProposal(
      name: name,
      document: contents.map(\.1).joined(separator: "\n\n---\n\n")
        .sanitizedForDisplay.truncated(to: Self.maximumDocumentLength),
      hasOpenTasks: tasks.contains("- [ ]"))
  }

  /// Reads a regular file contained in `root`, capped so an oversized file cannot exhaust memory.
  private static func readDocument(at url: URL, inside root: URL) -> String? {
    let resolved = url.resolvingSymlinksInPath()
    guard
      WorktreeSetup.isRegularFile(at: resolved),
      WorktreeSetup.contains(root, resolved, strictly: true),
      let handle = try? FileHandle(forReadingFrom: resolved)
    else { return nil }
    defer { try? handle.close() }
    let data: Data
    do {
      data = try handle.read(upToCount: (maximumDocumentLength + 1) * 4) ?? Data()
    } catch {
      return nil
    }
    return String(decoding: data, as: UTF8.self)
  }

  private static func isChangeName(_ name: String) -> Bool {
    !name.isEmpty && !name.hasPrefix("-")
      && name.utf8.allSatisfy {
        (0x61...0x7A).contains($0) || (0x30...0x39).contains($0) || $0 == 0x2D
      }
  }

  private func openSpec(_ arguments: [String], in worktree: Worktree) async throws -> String {
    // Notch Hub promises that nothing is reported to anyone.
    let command = try tools.command(
      "openspec", arguments, in: worktree.directory,
      adding: ["OPENSPEC_TELEMETRY": "0", "NO_COLOR": "1"])
    return try await processes.output(of: command)
  }
}
