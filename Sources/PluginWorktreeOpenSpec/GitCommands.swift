import DevHubCore
import Foundation

/// The arguments of every Git command the plugin runs.
///
/// Values come only from validated types. Refs are written in full (`refs/heads/…`) and paths
/// follow `--`, so no value can be read as an option.
enum GitCommands {
  static func fetch(_ base: GitBranchName) -> [String] {
    ["fetch", "--no-tags", "origin", "+refs/heads/\(base):\(remoteRef(base))"]
  }

  static let listWorktrees = ["worktree", "list", "--porcelain", "-z"]

  static func addWorktree(
    at directory: URL, creating branch: GitBranchName, from base: GitBranchName
  ) -> [String] {
    [
      "worktree", "add", "--no-track", "-b", branch.rawValue, "--", path(directory),
      remoteRef(base),
    ]
  }

  static func addWorktree(at directory: URL, checkingOut branch: GitBranchName) -> [String] {
    ["worktree", "add", "--", path(directory), branch.rawValue]
  }

  static func removeWorktree(at directory: URL, isForced: Bool) -> [String] {
    ["worktree", "remove"] + (isForced ? ["--force"] : []) + ["--", path(directory)]
  }

  /// Branches made for a ticket, most recently used first.
  static func branches(for key: IssueKey) -> [String] {
    [
      "for-each-ref", "--sort=-committerdate", "--format=%(refname:short)",
      "refs/heads/feat/\(key)", "refs/heads/feat/\(key)-*",
    ]
  }

  static let status = ["status", "--porcelain", "--untracked-files=all"]

  static let gitDirectory = ["rev-parse", "--absolute-git-dir"]

  /// Succeeds only if Git ignores the file.
  static func checkIgnored(_ relativePath: String) -> [String] {
    ["check-ignore", "--quiet", "--", relativePath]
  }

  static func push(_ branch: GitBranchName) -> [String] {
    ["push", "--set-upstream", "origin", "refs/heads/\(branch):refs/heads/\(branch)"]
  }

  static func path(_ directory: URL) -> String {
    let path = directory.path(percentEncoded: false)
    return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
  }

  private static func remoteRef(_ branch: GitBranchName) -> String {
    "refs/remotes/origin/\(branch)"
  }
}

/// Makes an accidental `git push origin` by an agent fail.
///
/// A guard rail, not a sandbox: a program that wants to push can name another URL.
enum PushGuard {
  static let environment = [
    "GIT_CONFIG_COUNT": "2",
    // An empty value clears push URLs from the repository's own configuration.
    "GIT_CONFIG_KEY_0": "remote.origin.pushurl",
    "GIT_CONFIG_VALUE_0": "",
    "GIT_CONFIG_KEY_1": "remote.origin.pushurl",
    "GIT_CONFIG_VALUE_1": "/dev/null/push-disabled-by-notch-hub",
  ]
}
