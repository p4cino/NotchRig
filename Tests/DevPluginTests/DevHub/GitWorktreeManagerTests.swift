import DevHubCore
import DevHubTestSupport
import Foundation
import NotchTestSupport
import Testing

@testable import PluginWorktreeOpenSpec

struct GitCommandsTests {
  private let directory = URL(filePath: "/w/APP-1", directoryHint: .isDirectory)

  @Test func buildsArguments() throws {
    let key = try issueKey("APP-1")
    let base = try #require(GitBranchName("release/2.0"))
    let branch = GitBranchName.feature(for: key, summary: "Login")
    #expect(
      GitCommands.fetch(base) == [
        "fetch", "--no-tags", "origin",
        "+refs/heads/release/2.0:refs/remotes/origin/release/2.0",
      ])
    #expect(
      GitCommands.addWorktree(at: directory, creating: branch, from: base) == [
        "worktree", "add", "--no-track", "-b", "feat/APP-1-login", "--", "/w/APP-1",
        "refs/remotes/origin/release/2.0",
      ])
    #expect(
      GitCommands.addWorktree(at: directory, checkingOut: branch)
        == ["worktree", "add", "--", "/w/APP-1", "feat/APP-1-login"])
    #expect(
      GitCommands.removeWorktree(at: directory, isForced: false)
        == ["worktree", "remove", "--", "/w/APP-1"])
    #expect(
      GitCommands.removeWorktree(at: directory, isForced: true)
        == ["worktree", "remove", "--force", "--", "/w/APP-1"])
    #expect(
      GitCommands.push(branch) == [
        "push", "--set-upstream", "origin",
        "refs/heads/feat/APP-1-login:refs/heads/feat/APP-1-login",
      ])
    #expect(GitCommands.checkIgnored("-x").suffix(2) == ["--", "-x"])
  }

  @Test func parsesRegistrations() {
    let output =
      "worktree /repo\0HEAD abc\0branch refs/heads/main\0\0"
      + "worktree /w/with\nnewline\0HEAD def\0detached\0\0"
    #expect(
      GitWorktreeManager.parseRegistrations(output) == [
        .init(path: "/repo", branch: "main"), .init(path: "/w/with\nnewline", branch: nil),
      ])
    #expect(GitWorktreeManager.parseRegistrations("") == [])
  }
}

/// Runs the real `git` against a temporary repository.
struct GitWorktreeManagerTests {
  private let repository: TemporaryRepository
  private let manager: GitWorktreeManager
  private let mapping: ValidatedRepoMapping
  private let key: IssueKey

  init() async throws {
    repository = try await TemporaryRepository()
    manager = GitWorktreeManager(tools: repository.tools, processes: repository.processes)
    mapping = try repository.mapping().validated()
    key = try issueKey("APP-1")
  }

  private var folder: TemporaryFolder { repository.folder }

  @Test func createsFromTheLatestRemoteBase() async throws {
    // Someone else pushes after the user's last fetch, and the local base branch has moved on.
    try await repository.git("clone", "--quiet", folder.path("origin.git"), folder.path("other"))
    try await repository.git("commit", "--allow-empty", "-m", "Remote work", in: "other")
    try await repository.git("push", "--quiet", "origin", "main", in: "other")
    try await repository.git("commit", "--allow-empty", "-m", "Local work")

    let worktree = try await manager.prepare(key, summary: "Add login", in: mapping)
    #expect(worktree.branch.rawValue == "feat/APP-1-add-login")
    #expect(folder.exists("worktrees/APP-1/README.md"))
    let subject = try await repository.git("log", "-1", "--format=%s", in: "worktrees/APP-1")
    #expect(subject == "Remote work")
    #expect(try await repository.git("branch", "--show-current") == "main")
    #expect(try await manager.worktrees(in: mapping) == [worktree])
  }

  @Test func resumesAsItIsEvenAfterARename() async throws {
    let first = try await manager.prepare(key, summary: "Old title", in: mapping)
    try folder.write("draft", to: "worktrees/APP-1/draft.txt")
    let second = try await manager.prepare(key, summary: "New title", in: mapping)
    #expect(second == first)
    #expect(folder.exists("worktrees/APP-1/draft.txt"))
  }

  @Test func removalKeepsTheBranchAndItCanBeResumed() async throws {
    let worktree = try await manager.prepare(key, summary: "Login", in: mapping)
    try await repository.git("commit", "--allow-empty", "-m", "Work", in: "worktrees/APP-1")
    try await manager.remove(worktree, from: mapping, discardingChanges: false)
    #expect(!folder.exists("worktrees/APP-1"))
    #expect(try await manager.worktrees(in: mapping).isEmpty)

    let resumed = try await manager.prepare(key, summary: "Renamed", in: mapping)
    #expect(resumed == worktree)
    let subject = try await repository.git("log", "-1", "--format=%s", in: "worktrees/APP-1")
    #expect(subject == "Work")
  }

  @Test func removalProtectsUncommittedChanges() async throws {
    let worktree = try await manager.prepare(key, summary: "Login", in: mapping)
    try folder.write("a", to: "worktrees/APP-1/new/a.txt")
    try folder.write("changed", to: "worktrees/APP-1/README.md")
    await #expect(throws: WorktreeError.uncommittedChanges(count: 2)) {
      try await manager.remove(worktree, from: mapping, discardingChanges: false)
    }
    #expect(folder.exists("worktrees/APP-1/new/a.txt"))
    try await manager.remove(worktree, from: mapping, discardingChanges: true)
    #expect(!folder.exists("worktrees/APP-1"))
  }

  @Test func recoversFromAManuallyDeletedFolder() async throws {
    let worktree = try await manager.prepare(key, summary: "Login", in: mapping)
    try FileManager.default.removeItem(at: worktree.directory)
    #expect(try await manager.worktrees(in: mapping).isEmpty)
    #expect(try await manager.prepare(key, summary: "Login", in: mapping) == worktree)
    #expect(folder.exists("worktrees/APP-1/README.md"))
  }

  @Test func refusesForeignFoldersAndBranches() async throws {
    try folder.write("mine", to: "worktrees/APP-1/file.txt")
    await #expect(throws: WorktreeError.pathOccupied(folder.path("worktrees/APP-1"))) {
      try await manager.prepare(key, summary: "Login", in: mapping)
    }
    #expect(folder.exists("worktrees/APP-1/file.txt"))

    let other = try issueKey("APP-2")
    _ = try await manager.prepare(other, summary: "Other", in: mapping)
    try await repository.git("checkout", "--quiet", "-b", "unrelated", in: "worktrees/APP-2")
    await #expect(throws: WorktreeError.unexpectedBranch("unrelated")) {
      try await manager.prepare(other, summary: "Other", in: mapping)
    }
  }

  @Test func refusesALinkInPlaceOfTheWorktree() async throws {
    try folder.write("x", to: "elsewhere/x")
    try folder.write("x", to: "worktrees/keep")
    try FileManager.default.createSymbolicLink(
      atPath: folder.path("worktrees/APP-1"), withDestinationPath: folder.path("elsewhere"))
    await #expect(throws: WorktreeError.pathOccupied(folder.path("worktrees/APP-1"))) {
      try await manager.prepare(key, summary: "Login", in: mapping)
    }
  }

  @Test func refusesARegisteredWorktreeReplacedByALink() async throws {
    let worktree = try await manager.prepare(key, summary: "Login", in: mapping)
    try folder.write("secret", to: "elsewhere/file.txt")
    try FileManager.default.removeItem(at: worktree.directory)
    try FileManager.default.createSymbolicLink(
      atPath: folder.path("worktrees/APP-1"), withDestinationPath: folder.path("elsewhere"))
    #expect(try await manager.worktrees(in: mapping).isEmpty)
    await #expect(throws: WorktreeError.pathOccupied(folder.path("worktrees/APP-1"))) {
      try await manager.prepare(key, summary: "Login", in: mapping)
    }
  }

  @Test func similarKeysDoNotShareBranches() async throws {
    let longer = try await manager.prepare(try issueKey("APP-12"), summary: "Twelve", in: mapping)
    try await manager.remove(longer, from: mapping, discardingChanges: false)
    let worktree = try await manager.prepare(key, summary: "One", in: mapping)
    #expect(worktree.branch.rawValue == "feat/APP-1-one")
  }

  @Test func reportsAMissingRepository() async throws {
    var broken = repository.mapping()
    broken.localRepoPath = folder.path("nothing")
    let mapping = try broken.validated()
    await #expect(throws: WorktreeError.self) {
      try await manager.prepare(key, summary: "x", in: mapping)
    }
  }

  @Test func guardBlocksPushAndTheAppCanStillPush() async throws {
    let worktree = try await manager.prepare(key, summary: "Login", in: mapping)
    let guarded = try repository.tools.command(
      "git", ["push", "origin", "HEAD"], in: worktree.directory, adding: PushGuard.environment)
    #expect(try await repository.processes.result(of: guarded).status != 0)
    let fetch = try repository.tools.command(
      "git", ["fetch", "origin"], in: worktree.directory, adding: PushGuard.environment)
    #expect(try await repository.processes.result(of: fetch).status == 0)
    let branches = { try await repository.git("branch", "--list", "feat/*", in: "origin.git") }
    #expect(try await branches().isEmpty)

    try await manager.push(worktree)
    #expect(try await branches().contains("feat/APP-1-login"))
  }

  // MARK: Setup

  private func setUp(_ mapping: RepoMapping) async throws {
    let mapping = try mapping.validated()
    let worktree = try await manager.prepare(key, summary: "Login", in: mapping)
    try await WorktreeSetup(git: manager).run(in: worktree, mapping: mapping)
  }

  @Test func setupCopiesIgnoredFilesAndRunsTheHookOnce() async throws {
    try folder.write("A=1", to: "repo/.env")
    try folder.write(
      "#!/bin/sh\necho \"$@\" >> \"\(folder.path("hook.log"))\"\n", to: "bin/npm",
      isExecutable: true)
    let mapping = repository.mapping(hook: .npmCleanInstall, copiedFiles: [".env", "missing.env"])
    try await setUp(mapping)
    try await setUp(mapping)
    #expect(folder.exists("worktrees/APP-1/.env"))
    let log = try String(contentsOfFile: folder.path("hook.log"), encoding: .utf8)
    #expect(log == "ci\n")
    #expect(try await repository.git("status", "--porcelain", in: "worktrees/APP-1").isEmpty)
  }

  @Test func setupRefusesFilesGitWouldCommit() async throws {
    try folder.write("secret", to: "repo/secrets.txt")
    await #expect(throws: WorktreeError.unsafeCopy("secrets.txt")) {
      try await setUp(repository.mapping(copiedFiles: ["secrets.txt"]))
    }
    #expect(!folder.exists("worktrees/APP-1/secrets.txt"))
  }

  @Test func setupRefusesLinksThatLeaveTheRepository() async throws {
    try folder.write("outside", to: "outside.env")
    try FileManager.default.createSymbolicLink(
      atPath: folder.path("repo/.env"), withDestinationPath: folder.path("outside.env"))
    await #expect(throws: WorktreeError.unsafeCopy(".env")) {
      try await setUp(repository.mapping(copiedFiles: [".env"]))
    }
  }

  @Test func setupRefusesDirectoriesAndSelfLinks() async throws {
    try FileManager.default.createSymbolicLink(
      atPath: folder.path("repo/.env"), withDestinationPath: ".")
    await #expect(throws: WorktreeError.unsafeCopy(".env")) {
      try await setUp(repository.mapping(copiedFiles: [".env"]))
    }
    try folder.write("a", to: "repo/node_modules/pkg/index.js")
    await #expect(throws: WorktreeError.unsafeCopy("node_modules")) {
      try await setUp(repository.mapping(copiedFiles: ["node_modules"]))
    }
  }

  @Test func failedHookRunsAgain() async throws {
    try folder.write("#!/bin/sh\necho offline >&2\nexit 1\n", to: "bin/npm", isExecutable: true)
    let mapping = repository.mapping(hook: .npmCleanInstall)
    await #expect(throws: ProcessError.failed(program: "npm", status: 1, message: "offline")) {
      try await setUp(mapping)
    }
    try folder.write("#!/bin/sh\n", to: "bin/npm", isExecutable: true)
    try await setUp(mapping)
  }
}
