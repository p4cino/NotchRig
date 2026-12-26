import DevHubCore
import Foundation

/// Prepares a new worktree once: copies ignored files such as `.env` and runs the allowlisted
/// hook.
struct WorktreeSetup: Sendable {
  private static let markerName = "notch-hub-setup-done"

  let git: GitWorktreeManager

  /// Does nothing if an earlier run completed. An interrupted setup starts again.
  func run(in worktree: Worktree, mapping: ValidatedRepoMapping) async throws {
    let marker = try await git.gitDirectory(of: worktree).appending(path: Self.markerName)
    guard !FileManager.default.fileExists(atPath: marker.path(percentEncoded: false)) else {
      return
    }
    for file in mapping.copiedFiles {
      try await copy(file, from: mapping.repository, to: worktree)
    }
    if let hook = mapping.postWorktreeHook, let tool = hook.command.first {
      let command = try git.tools.command(
        tool, Array(hook.command.dropFirst()), in: worktree.directory)
      try await git.processes.output(of: command)
    }
    try Data().write(to: marker)
  }

  /// Skips files that are missing in the repository or already present in the worktree. Never
  /// logs or returns file contents.
  private func copy(_ file: String, from repository: URL, to worktree: Worktree) async throws {
    let source = repository.appending(path: file)
    let target = worktree.directory.appending(path: file)
    let files = FileManager.default
    guard
      files.fileExists(atPath: source.path(percentEncoded: false)),
      !GitWorktreeManager.itemExists(at: target)
    else { return }
    let resolvedSource = source.resolvingSymlinksInPath()
    let isContained =
      Self.isRegularFile(at: resolvedSource)
      && Self.contains(repository, resolvedSource, strictly: true)
      && Self.contains(worktree.directory, Self.nearestExistingFolder(above: target))
    guard isContained, try await git.isIgnored(file, in: worktree) else {
      throw WorktreeError.unsafeCopy(file)
    }
    let targetParent = target.deletingLastPathComponent()
    try files.createDirectory(at: targetParent, withIntermediateDirectories: true)
    guard Self.contains(worktree.directory, targetParent) else {
      throw WorktreeError.unsafeCopy(file)
    }
    try files.copyItem(at: resolvedSource, to: target)
  }

  /// Links can be resolved only for paths that exist.
  private static func nearestExistingFolder(above item: URL) -> URL {
    var folder = item.deletingLastPathComponent()
    while folder.pathComponents.count > 1,
      !FileManager.default.fileExists(atPath: folder.path(percentEncoded: false))
    {
      folder.deleteLastPathComponent()
    }
    return folder
  }

  static func isRegularFile(at url: URL) -> Bool {
    let attributes = try? FileManager.default.attributesOfItem(atPath: GitCommands.path(url))
    return attributes?[.type] as? FileAttributeType == .typeRegular
  }

  /// Follows symbolic links, which could otherwise lead out of the folder.
  static func contains(_ folder: URL, _ item: URL, strictly: Bool = false) -> Bool {
    let folder = folder.resolvingSymlinksInPath().standardizedFileURL.pathComponents
    let item = item.resolvingSymlinksInPath().standardizedFileURL.pathComponents
    return item.starts(with: folder) && (!strictly || item.count > folder.count)
  }
}
