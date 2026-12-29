import DevHubCore
import Foundation

/// An isolated checkout for one ticket.
struct Worktree: Hashable, Sendable {
  let key: IssueKey
  let directory: URL
  let branch: GitBranchName
}

enum WorktreeError: UserFacingError, Hashable, Sendable {
  case notARepository(String)
  /// The path exists but is not a worktree of this repository.
  case pathOccupied(String)
  /// The worktree is there, but someone switched it to an unrelated branch.
  case unexpectedBranch(String)
  case uncommittedChanges(count: Int)
  case unsafeCopy(String)

  var description: String {
    switch self {
    case .notARepository(let path): L10n.format("“%@” is not a Git repository.", path)
    case .pathOccupied(let path):
      L10n.format("“%@” already exists and is not a worktree of this repo.", path)
    case .unexpectedBranch(let branch):
      L10n.format("The worktree is on “%@”, which does not belong to this ticket.", branch)
    case .uncommittedChanges(let count):
      L10n.format("The worktree has %lld uncommitted changes.", count)
    case .unsafeCopy(let file):
      L10n.format(
        "“%@” was not copied: Git does not ignore it, or it leads outside the repository.", file)
    }
  }
}

/// Creates, resumes and removes worktrees.
struct GitWorktreeManager: Sendable {
  let tools: ToolEnvironment
  let processes: any ProcessRunning

  /// Returns the ticket's worktree, creating it only if needed.
  ///
  /// An existing worktree is reused as it is. If only the branch is left, for example after a
  /// cleanup, it is checked out again. Otherwise a new branch starts at `origin/<base>`.
  func prepare(
    _ key: IssueKey, summary: String, in mapping: ValidatedRepoMapping
  ) async throws -> Worktree {
    let directory = mapping.worktreeDirectory(for: key)
    if let existing = try await registeredWorktree(for: key, in: mapping) {
      if Self.isWorktreeDirectory(at: directory) {
        return existing
      }
      guard !Self.itemExists(at: directory) else {
        throw WorktreeError.pathOccupied(GitCommands.path(directory))
      }
      // The folder was deleted by hand. Clear Git's record of it, and of no other worktree.
      try await git(GitCommands.removeWorktree(at: directory, isForced: false), in: mapping)
    }
    guard !Self.itemExists(at: directory) else {
      throw WorktreeError.pathOccupied(GitCommands.path(directory))
    }
    try FileManager.default.createDirectory(
      at: mapping.worktreesRoot, withIntermediateDirectories: true)

    let newBranch = GitBranchName.feature(for: key, summary: summary)
    let branches = try await git(GitCommands.branches(for: key), in: mapping)
      .split(separator: "\n").compactMap { GitBranchName(String($0)) }
    let branch = branches.contains(newBranch) ? newBranch : branches.first
    if let branch {
      try await git(GitCommands.addWorktree(at: directory, checkingOut: branch), in: mapping)
      return Worktree(key: key, directory: directory, branch: branch)
    }
    try await git(GitCommands.fetch(mapping.baseBranch), in: mapping)
    try await git(
      GitCommands.addWorktree(at: directory, creating: newBranch, from: mapping.baseBranch),
      in: mapping)
    return Worktree(key: key, directory: directory, branch: newBranch)
  }

  /// Worktrees of tickets, in the folder the mapping names. Others are not the plugin's business.
  func worktrees(in mapping: ValidatedRepoMapping) async throws -> [Worktree] {
    try await registrations(in: mapping).compactMap { registration in
      let name = URL(filePath: registration.path).lastPathComponent
      guard
        let key = IssueKey(name), key.projectPrefix == mapping.projectPrefix,
        Self.isSame(registration.path, mapping.worktreeDirectory(for: key)),
        Self.isWorktreeDirectory(at: mapping.worktreeDirectory(for: key)),
        let branch = registration.branch.flatMap(GitBranchName.init), branch.belongs(to: key)
      else { return nil }
      return Worktree(key: key, directory: mapping.worktreeDirectory(for: key), branch: branch)
    }
  }

  /// Number of modified and untracked files.
  func uncommittedChanges(in worktree: Worktree) async throws -> Int {
    try await git(GitCommands.status, at: worktree.directory).split(separator: "\n").count
  }

  /// Runs `git worktree remove`. The branch and its commits stay.
  ///
  /// Throws `uncommittedChanges` unless the user agreed to lose them.
  func remove(
    _ worktree: Worktree, from mapping: ValidatedRepoMapping, discardingChanges: Bool
  ) async throws {
    if !discardingChanges {
      let count = try await uncommittedChanges(in: worktree)
      guard count == 0 else { throw WorktreeError.uncommittedChanges(count: count) }
    }
    try await git(
      GitCommands.removeWorktree(at: worktree.directory, isForced: discardingChanges), in: mapping)
  }

  func push(_ worktree: Worktree) async throws {
    try await git(GitCommands.push(worktree.branch), at: worktree.directory)
  }

  /// Whether Git ignores the file, so that no agent can commit it by accident.
  func isIgnored(_ relativePath: String, in worktree: Worktree) async throws -> Bool {
    let command = try command(GitCommands.checkIgnored(relativePath), at: worktree.directory)
    return try await processes.result(of: command).status == 0
  }

  /// Git's private folder for this worktree. It disappears together with the worktree.
  func gitDirectory(of worktree: Worktree) async throws -> URL {
    let path = try await git(GitCommands.gitDirectory, at: worktree.directory)
    return URL(filePath: path, directoryHint: .isDirectory)
  }

  // MARK: Registered worktrees

  struct Registration: Hashable {
    let path: String
    /// `nil` for a detached `HEAD`.
    var branch: String?
  }

  /// Parses `git worktree list --porcelain -z`: attributes end with NUL, records with another.
  static func parseRegistrations(_ output: String) -> [Registration] {
    var registrations: [Registration] = []
    for attribute in output.split(separator: "\0") {
      if let path = attribute.removingPrefix("worktree ") {
        registrations.append(Registration(path: path))
      } else if let branch = attribute.removingPrefix("branch refs/heads/"), !registrations.isEmpty
      {
        registrations[registrations.count - 1].branch = branch
      }
    }
    return registrations
  }

  private func registrations(in mapping: ValidatedRepoMapping) async throws -> [Registration] {
    Self.parseRegistrations(try await git(GitCommands.listWorktrees, in: mapping))
  }

  private func registeredWorktree(
    for key: IssueKey, in mapping: ValidatedRepoMapping
  ) async throws -> Worktree? {
    let directory = mapping.worktreeDirectory(for: key)
    let registration = try await registrations(in: mapping)
      .first { Self.isSame($0.path, directory) }
    guard let registration else { return nil }
    guard let branch = registration.branch.flatMap(GitBranchName.init), branch.belongs(to: key)
    else {
      throw WorktreeError.unexpectedBranch(
        (registration.branch ?? L10n.string("a detached HEAD")).sanitizedForDisplay)
    }
    return Worktree(key: key, directory: directory, branch: branch)
  }

  /// Git reports resolved paths, so a root behind a symbolic link needs the same treatment. The
  /// last component is compared as it is: a link in place of the worktree must not match.
  private static func isSame(_ registeredPath: String, _ directory: URL) -> Bool {
    let registered = URL(filePath: registeredPath)
    return registered.lastPathComponent == directory.lastPathComponent
      && GitCommands.path(
        registered.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL)
        == GitCommands.path(
          directory.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL)
  }

  /// Uses `lstat`, so a symbolic link in place of a worktree is never mistaken for a folder.
  private static func isWorktreeDirectory(at url: URL) -> Bool {
    let attributes = try? FileManager.default.attributesOfItem(atPath: GitCommands.path(url))
    return attributes?[.type] as? FileAttributeType == .typeDirectory
      && itemExists(at: url.appending(path: ".git"))
  }

  /// Unlike `fileExists`, also notices a dangling symbolic link.
  static func itemExists(at url: URL) -> Bool {
    (try? FileManager.default.attributesOfItem(atPath: GitCommands.path(url))) != nil
  }

  // MARK: Running Git

  @discardableResult
  private func git(_ arguments: [String], in mapping: ValidatedRepoMapping) async throws -> String {
    guard Self.itemExists(at: mapping.repository.appending(path: ".git")) else {
      throw WorktreeError.notARepository(GitCommands.path(mapping.repository))
    }
    return try await git(arguments, at: mapping.repository)
  }

  @discardableResult
  private func git(_ arguments: [String], at directory: URL) async throws -> String {
    try await processes.output(of: command(arguments, at: directory))
  }

  private func command(
    _ arguments: [String], at directory: URL
  ) throws(ProcessError) -> ProcessCommand {
    // Nobody could answer a password prompt.
    try tools.command("git", arguments, in: directory, adding: ["GIT_TERMINAL_PROMPT": "0"])
  }
}

extension Substring {
  fileprivate func removingPrefix(_ prefix: String) -> String? {
    hasPrefix(prefix) ? String(dropFirst(prefix.count)) : nil
  }
}
