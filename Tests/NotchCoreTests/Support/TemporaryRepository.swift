import DevHubCore
import Foundation
import Testing

/// A folder that is deleted together with this object.
final class TemporaryFolder: Sendable {
  let url: URL

  init() throws {
    // Resolved, because the temporary directory of macOS is behind a symbolic link.
    url = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
      .appending(path: "notch-hub-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  }

  deinit {
    try? FileManager.default.removeItem(at: url)
  }

  func path(_ relativePath: String) -> String {
    url.appending(path: relativePath).path(percentEncoded: false)
  }

  func write(_ text: String, to relativePath: String, isExecutable: Bool = false) throws {
    let file = url.appending(path: relativePath)
    try FileManager.default.createDirectory(
      at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: file)
    if isExecutable {
      try FileManager.default.setAttributes(
        [.posixPermissions: 0o755], ofItemAtPath: path(relativePath))
    }
  }

  func exists(_ relativePath: String) -> Bool {
    FileManager.default.fileExists(atPath: path(relativePath))
  }
}

/// A clone of a local bare “origin”, isolated from the developer's own Git configuration.
struct TemporaryRepository {
  let folder: TemporaryFolder
  let tools: ToolEnvironment
  let processes = ProcessRunner(gracePeriod: .milliseconds(200))

  init() async throws {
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
  func git(_ arguments: String..., in directory: String = "repo") async throws -> String {
    try await processes.output(
      of: tools.command("git", arguments, in: folder.url.appending(path: directory)))
  }

  func mapping(
    hook: PostWorktreeHook? = nil, copiedFiles: [String] = []
  ) -> RepoMapping {
    RepoMapping(
      projectPrefix: "APP", localRepoPath: folder.path("repo"),
      worktreesRoot: folder.path("worktrees"), postWorktreeHook: hook, copiedFiles: copiedFiles)
  }

  /// Installs a stand-in for `openspec` that records its arguments.
  func installOpenSpec(version: String = "2.4.2") throws {
    try folder.write(
      """
      #!/bin/sh
      if [ "$1" = "--version" ]; then echo "\(version)"; exit 0; fi
      echo "$@" >> "\(folder.path("openspec.log"))"
      mkdir -p openspec/changes/archive
      """, to: "bin/openspec", isExecutable: true)
  }
}
