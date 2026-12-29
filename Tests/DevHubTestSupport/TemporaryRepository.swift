import DevHubCore
import Foundation
import NotchTestSupport
import Testing

/// A clone of a local bare “origin”, isolated from the developer's own Git configuration.
public struct TemporaryRepository: Sendable {
  public let folder: TemporaryFolder
  public let tools: ToolEnvironment
  public let processes = ProcessRunner(gracePeriod: .milliseconds(200))

  public init() async throws {
    folder = try TemporaryFolder()
    var environment = ProcessInfo.processInfo.environment
    environment["HOME"] = folder.path("home")
    environment["XDG_CONFIG_HOME"] = folder.path("home")
    environment["GIT_CONFIG_NOSYSTEM"] = "1"
    environment["GIT_AUTHOR_NAME"] = "Test"
    environment["GIT_AUTHOR_EMAIL"] = "test@example.com"
    environment["GIT_COMMITTER_NAME"] = "Test"
    environment["GIT_COMMITTER_EMAIL"] = "test@example.com"
    tools = ToolEnvironment(extraDirectories: [folder.path("bin")], inherited: environment)

    try await git("init", "--bare", "--initial-branch=main", folder.path("origin.git"), in: "")
    try await git("clone", "--quiet", folder.path("origin.git"), folder.path("repo"), in: "")
    try folder.write("# App\n", to: "repo/README.md")
    try folder.write(".env\nnode_modules\n", to: "repo/.gitignore")
    try await git("checkout", "-B", "main")
    try await git("add", ".")
    try await git("commit", "--quiet", "-m", "Initial commit")
    try await git("push", "--quiet", "origin", "main")
  }

  @discardableResult
  public func git(_ arguments: String..., in directory: String = "repo") async throws -> String {
    try await processes.output(
      of: tools.command("git", arguments, in: folder.url.appending(path: directory)))
  }

  public func mapping(
    hook: PostWorktreeHook? = nil, copiedFiles: [String] = []
  ) -> RepoMapping {
    RepoMapping(
      projectPrefix: "APP", localRepoPath: folder.path("repo"),
      worktreesRoot: folder.path("worktrees"), postWorktreeHook: hook, copiedFiles: copiedFiles)
  }

  /// Installs a stand-in for `openspec` that records its arguments.
  public func installOpenSpec(version: String = "2.4.2") throws {
    try folder.write(
      """
      #!/bin/sh
      if [ "$1" = "--version" ]; then echo "\(version)"; exit 0; fi
      echo "$@" >> "\(folder.path("openspec.log"))"
      mkdir -p openspec/changes/archive
      """, to: "bin/openspec", isExecutable: true)
  }
}
