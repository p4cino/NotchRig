import Foundation

/// A command that may run once in a new worktree. This list is the allowlist: the arguments are
/// fixed here and nothing in the configuration can change them.
public enum PostWorktreeHook: String, CaseIterable, Codable, Sendable {
  case pnpmInstall
  case npmCleanInstall
  case yarnInstall
  case bunInstall
  case uvSync
  case bundleInstall
  case swiftPackageResolve

  /// Executable name followed by its arguments.
  public var command: [String] {
    switch self {
    case .pnpmInstall: ["pnpm", "install", "--frozen-lockfile"]
    case .npmCleanInstall: ["npm", "ci"]
    case .yarnInstall: ["yarn", "install"]
    case .bunInstall: ["bun", "install", "--frozen-lockfile"]
    case .uvSync: ["uv", "sync"]
    case .bundleInstall: ["bundle", "install"]
    case .swiftPackageResolve: ["swift", "package", "resolve"]
    }
  }
}

/// Connects a Jira project to a local Git repository.
public struct RepoMapping: Identifiable, Hashable, Codable, Sendable {
  public enum Problem: UserFacingError, Hashable, Sendable {
    case invalidProjectPrefix
    case invalidRepoPath
    case invalidBaseBranch
    case invalidWorktreesRoot
    case invalidCopiedFile(String)

    public var description: String {
      switch self {
      case .invalidProjectPrefix: "The project prefix must look like APP or WEB2."
      case .invalidRepoPath: "The repository must be an absolute path."
      case .invalidBaseBranch: "The base branch name is not valid."
      case .invalidWorktreesRoot:
        "The worktrees folder must be an absolute path other than the repository itself."
      case .invalidCopiedFile(let path):
        "“\(path)” must be a path inside the repository, without “..”."
      }
    }
  }

  public let id: UUID
  /// Issue key prefix, for example `APP` for `APP-123`.
  public var projectPrefix: String
  public var localRepoPath: String
  public var baseBranch: String
  /// Worktrees are created at `<worktreesRoot>/<KEY>`.
  public var worktreesRoot: String
  public var postWorktreeHook: PostWorktreeHook?
  /// Files to copy from the main checkout into a new worktree, such as `.env`. Relative to the
  /// repository, and copied only if Git ignores them.
  public var copiedFiles: [String]

  public init(
    id: UUID = UUID(),
    projectPrefix: String,
    localRepoPath: String,
    baseBranch: String = "main",
    worktreesRoot: String,
    postWorktreeHook: PostWorktreeHook? = nil,
    copiedFiles: [String] = []
  ) {
    self.id = id
    self.projectPrefix = projectPrefix
    self.localRepoPath = localRepoPath
    self.baseBranch = baseBranch
    self.worktreesRoot = worktreesRoot
    self.postWorktreeHook = postWorktreeHook
    self.copiedFiles = copiedFiles
  }

  /// Tolerates missing optional values and hooks this version does not know.
  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    id = (try? container.decode(UUID.self, forKey: .id)) ?? UUID()
    projectPrefix = try container.decode(String.self, forKey: .projectPrefix)
    localRepoPath = try container.decode(String.self, forKey: .localRepoPath)
    baseBranch = try container.decode(String.self, forKey: .baseBranch)
    worktreesRoot = try container.decode(String.self, forKey: .worktreesRoot)
    postWorktreeHook = try? container.decode(PostWorktreeHook.self, forKey: .postWorktreeHook)
    copiedFiles = (try? container.decode([String].self, forKey: .copiedFiles)) ?? []
  }

  /// The mapping with every value checked.
  public func validated() throws(Problem) -> ValidatedRepoMapping {
    guard IssueKey.isValidPrefix(projectPrefix) else { throw .invalidProjectPrefix }
    guard let repository = Self.directory(localRepoPath) else { throw .invalidRepoPath }
    guard let base = GitBranchName(baseBranch) else { throw .invalidBaseBranch }
    guard let root = Self.directory(worktreesRoot), root != repository else {
      throw .invalidWorktreesRoot
    }
    // A worktrees folder inside the checkout makes `git worktree add` succeed and then leaves the
    // main worktree permanently dirty: `git status` reports the folder, and an agent running there
    // can commit it.
    let repositoryPath = repository.standardizedFileURL.path
    let rootPath = root.standardizedFileURL.path
    guard !rootPath.hasPrefix(repositoryPath.hasSuffix("/") ? repositoryPath : repositoryPath + "/")
    else { throw .invalidWorktreesRoot }
    // A blank line in Settings produces an empty element.
    let copiedFiles = copiedFiles.filter { !$0.isEmpty }
    for file in copiedFiles where !Self.isSafeRelativePath(file) {
      throw .invalidCopiedFile(file)
    }
    return ValidatedRepoMapping(
      projectPrefix: projectPrefix,
      repository: repository,
      baseBranch: base,
      worktreesRoot: root,
      postWorktreeHook: postWorktreeHook,
      copiedFiles: copiedFiles
    )
  }

  private static func directory(_ path: String) -> URL? {
    let expanded = (path as NSString).expandingTildeInPath
    guard expanded.hasPrefix("/"), !expanded.contains("\0") else { return nil }
    let url = URL(filePath: expanded, directoryHint: .isDirectory).standardizedFileURL
    return url.path(percentEncoded: false) == "/" ? nil : url
  }

  private static func isSafeRelativePath(_ path: String) -> Bool {
    let components = path.lowercased().split(separator: "/", omittingEmptySubsequences: false)
    return !path.contains("\0")
      && components.allSatisfy { !["", ".", "..", ".git"].contains($0) }
  }
}

/// A `RepoMapping` that passed validation. Only this type reaches Git and the file system.
public struct ValidatedRepoMapping: Hashable, Sendable {
  public let projectPrefix: String
  public let repository: URL
  public let baseBranch: GitBranchName
  public let worktreesRoot: URL
  public let postWorktreeHook: PostWorktreeHook?
  public let copiedFiles: [String]

  /// `<worktreesRoot>/<KEY>`.
  public func worktreeDirectory(for key: IssueKey) -> URL {
    worktreesRoot.appending(path: key.description, directoryHint: .isDirectory)
  }
}
