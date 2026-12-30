import DevHubCore
import DevHubTestSupport
import Foundation
import NotchTestSupport
import Testing

struct DevHubContractsTests {
  @Test(arguments: ["APP-1", "WEB2-123", "A_B-9"])
  func acceptsIssueKeys(text: String) {
    #expect(IssueKey(text)?.description == text)
  }

  @Test(arguments: [
    "", "APP", "APP-", "-1", "app-1", "APP-1/..", "../APP-1", "APP-1 ", "--force", "APP-1-2",
    "APP-1\n", "APP-\u{0661}", "APP-1234567890123", "2APP-1", "APP;rm-1",
  ])
  func rejectsUnsafeIssueKeys(text: String) {
    #expect(IssueKey(text) == nil)
  }

  @Test(arguments: [
    ("Add login screen", "add-login-screen"),
    ("  --force $(rm -rf /) `x`; ../..  ", "force-rm-rf-x"),
    ("Zażółć gęślą jaźń", "zazolc-gesla-jazn"),
    ("修复登录", "task"),
    ("", "task"),
    ("One two three four five six seven eight nine ten", "one-two-three-four-five-six-seven-eight"),
    (String(repeating: "x", count: 80), String(repeating: "x", count: 40)),
  ])
  func makesSlugs(text: String, slug: String) {
    #expect(Slug.make(from: text) == slug)
  }

  @Test(arguments: ["main", "release/2.0", "feat/APP-1-login_x", "v1.2"])
  func acceptsBranchNames(name: String) {
    #expect(GitBranchName(name)?.rawValue == name)
  }

  @Test(arguments: [
    "", "-main", "--upload-pack=x", "feat/-x", "a..b", "a//b", "/a", "a/", ".hidden", "a/.b",
    "a.lock", "a.", "HEAD", "a b", "a~1", "a^", "a:b", "a\\b", "a@{1}", "a\nb", "zażółć",
    String(repeating: "a", count: 201),
  ])
  func rejectsUnsafeBranchNames(name: String) {
    #expect(GitBranchName(name) == nil)
  }

  @Test func featureBranchBelongsToItsTicketOnly() throws {
    let branch = GitBranchName.feature(for: try issueKey("APP-1"), summary: "Fix: “crash”!")
    #expect(branch.rawValue == "feat/APP-1-fix-crash")
    #expect(GitBranchName(branch.rawValue) == branch)
    #expect(branch.belongs(to: try issueKey("APP-1")))
    #expect(!branch.belongs(to: try issueKey("APP-12")))
    let longer = GitBranchName.feature(for: try issueKey("APP-12"), summary: "x")
    #expect(!longer.belongs(to: try issueKey("APP-1")))
  }

  // MARK: Repository mapping

  private func mapping(
    prefix: String = "APP", repository: String = "/code/app", base: String = "main",
    root: String = "/code/worktrees", files: [String] = []
  ) -> RepoMapping {
    RepoMapping(
      projectPrefix: prefix, localRepoPath: repository, baseBranch: base, worktreesRoot: root,
      copiedFiles: files)
  }

  @Test func worktreeLivesDirectlyBelowTheRoot() throws {
    let mapping = try mapping(root: "/code/x/../worktrees/").validated()
    let directory = mapping.worktreeDirectory(for: try issueKey("APP-7"))
    #expect(directory.path(percentEncoded: false) == "/code/worktrees/APP-7/")
  }

  @Test func expandsHomeFolder() throws {
    let repository = try mapping(repository: "~/app").validated().repository
    #expect(!repository.path(percentEncoded: false).contains("~"))
  }

  @Test func reportsInvalidMappings() {
    typealias Problem = RepoMapping.Problem
    #expect(throws: Problem.invalidProjectPrefix) { try mapping(prefix: "app").validated() }
    #expect(throws: Problem.invalidRepoPath) { try mapping(repository: "code").validated() }
    #expect(throws: Problem.invalidRepoPath) { try mapping(repository: "/").validated() }
    #expect(throws: Problem.invalidBaseBranch) { try mapping(base: "--x").validated() }
    #expect(throws: Problem.invalidWorktreesRoot) { try mapping(root: "worktrees").validated() }
    #expect(throws: Problem.invalidWorktreesRoot) { try mapping(root: "/").validated() }
    #expect(throws: Problem.invalidWorktreesRoot) { try mapping(root: "/code/app/").validated() }
    #expect(throws: Problem.invalidWorktreesRoot) {
      try mapping(root: "/code/app/sub").validated()
    }
  }

  @Test func blankWorktreesRootDefaultsNextToRepository() throws {
    let defaultFromEmpty = try mapping(repository: "/code/app", root: "").validated()
    #expect(defaultFromEmpty.worktreesRoot.path(percentEncoded: false) == "/code/app-worktrees/")
    let defaultFromSpaces = try mapping(repository: "/code/app/", root: "   ").validated()
    #expect(defaultFromSpaces.worktreesRoot.path(percentEncoded: false) == "/code/app-worktrees/")
    #expect(
      mapping(repository: "/code/app", root: "").defaultWorktreesRootPath == "/code/app-worktrees")
    #expect(mapping(repository: "", root: "").defaultWorktreesRootPath == nil)

    let json = #"{"projectPrefix":"APP","localRepoPath":"/code/app","baseBranch":"main"}"#
    let decoded = try JSONDecoder().decode(RepoMapping.self, from: Data(json.utf8))
    #expect(decoded.worktreesRoot == "")
    #expect(
      try decoded.validated().worktreesRoot.path(percentEncoded: false) == "/code/app-worktrees/")
  }

  @Test(arguments: ["../.env", "/etc/passwd", "a/../../b", ".git/config", ".GIT/hooks", "a//b"])
  func rejectsCopiedFilesOutsideTheRepository(file: String) {
    #expect(throws: RepoMapping.Problem.invalidCopiedFile(file)) {
      try mapping(files: [file]).validated()
    }
  }

  @Test func ignoresBlankCopiedFiles() throws {
    #expect(try mapping(files: ["", ".env"]).validated().copiedFiles == [".env"])
  }

  @Test func mappingSurvivesUnknownHook() throws {
    let json = """
      {"projectPrefix":"APP","localRepoPath":"/a","baseBranch":"main","worktreesRoot":"/b",
       "postWorktreeHook":"rm -rf /"}
      """
    let mapping = try JSONDecoder().decode(RepoMapping.self, from: Data(json.utf8))
    #expect(mapping.postWorktreeHook == nil)
    #expect(mapping.copiedFiles == [])
  }

  @Test func hooksNeverUseAShell() {
    for hook in PostWorktreeHook.allCases {
      #expect(!["sh", "bash", "zsh", "env"].contains(hook.command[0]))
    }
  }

  @Test func wrongTypedWorktreesRootFailsDecode() {
    let json =
      #"{"projectPrefix":"APP","localRepoPath":"/code/app","baseBranch":"main","worktreesRoot":123}"#
    #expect(throws: DecodingError.self) {
      try JSONDecoder().decode(RepoMapping.self, from: Data(json.utf8))
    }
  }

  @Test func stripsTrailingSlash() {
    #expect(RepoMapping.stripTrailingSlash("/") == "/")
    #expect(RepoMapping.stripTrailingSlash("/code/app/") == "/code/app")
    #expect(RepoMapping.stripTrailingSlash("/code/app") == "/code/app")
    #expect(RepoMapping.stripTrailingSlash("") == "")
  }

  @Test func displaysPathsRelativeToHome() {
    #expect(
      RepoMapping.displayPath("/Users/alice/Developer/app", homeDirectory: "/Users/alice")
        == "~/Developer/app")
    #expect(
      RepoMapping.displayPath("/Users/alice/Developer/app", homeDirectory: "/Users/alice/")
        == "~/Developer/app")
    #expect(RepoMapping.displayPath("/Users/alice", homeDirectory: "/Users/alice") == "~")
    #expect(
      RepoMapping.displayPath("/opt/src/app", homeDirectory: "/Users/alice") == "/opt/src/app")
  }

  @Test func findsExistingDirectoryAndRejectsInvalidPaths() throws {
    let folder = try TemporaryFolder()
    try folder.write("hi", to: "repo/sub/file.txt")
    let repoURL = folder.url.appending(path: "repo", directoryHint: .isDirectory)
      .standardizedFileURL

    #expect(
      RepoMapping.existingDirectory(for: "  \(repoURL.path(percentEncoded: false))  ") == repoURL)
    #expect(
      RepoMapping.existingDirectory(for: folder.path("repo/missing/nested"))
        == repoURL)
    #expect(RepoMapping.existingDirectory(for: "") == nil)
    #expect(RepoMapping.existingDirectory(for: "   ") == nil)
    #expect(RepoMapping.existingDirectory(for: "relative/path") == nil)
    #expect(RepoMapping.existingDirectory(for: "/tmp/bad\0path") == nil)
  }

  @Test func exposesRepositoryURLWithTrimming() {
    #expect(
      mapping(repository: "  /code/app/  ").repositoryURL?.path(percentEncoded: false)
        == "/code/app/")
    #expect(mapping(repository: "   ").repositoryURL == nil)
    #expect(mapping(repository: "relative").repositoryURL == nil)
    #expect(mapping(repository: "/").repositoryURL == nil)
    #expect(mapping(repository: "/code/\0app").repositoryURL == nil)
  }

  @Test func computesRelativeCopiedFilePathAndRejectsSymlinkEscapes() throws {
    let folder = try TemporaryFolder()
    let realRepo = folder.url.appending(path: "real-repo", directoryHint: .isDirectory)
    let linkedRepo = folder.url.appending(path: "linked-repo", directoryHint: .isDirectory)
    let outsideFile = try folder.file("outside/secret.env", "SECRET=1")
    try folder.file("real-repo/.env", "OK=1")
    try folder.file("real-repo/config/.env.local", "OK=2")
    try folder.file("real-repo/.git/config", "[core]")

    let manager = FileManager.default
    try manager.createSymbolicLink(at: linkedRepo, withDestinationURL: realRepo)
    try manager.createSymbolicLink(
      at: realRepo.appending(path: "escape-link"), withDestinationURL: outsideFile)
    try manager.createSymbolicLink(
      at: realRepo.appending(path: "inside-link"),
      withDestinationURL: realRepo.appending(path: "config/.env.local"))

    let repoMapping = mapping(repository: linkedRepo.path(percentEncoded: false))
    #expect(
      repoMapping.relativeCopiedFilePath(for: linkedRepo.appending(path: ".env")) == ".env")
    #expect(
      repoMapping.relativeCopiedFilePath(for: realRepo.appending(path: "config/.env.local"))
        == "config/.env.local")
    #expect(
      repoMapping.relativeCopiedFilePath(for: linkedRepo.appending(path: "inside-link"))
        == "inside-link")
    #expect(
      repoMapping.relativeCopiedFilePath(for: linkedRepo.appending(path: "escape-link")) == nil)
    #expect(repoMapping.relativeCopiedFilePath(for: outsideFile) == nil)
    #expect(
      repoMapping.relativeCopiedFilePath(for: linkedRepo.appending(path: ".git/config")) == nil)
  }

  // MARK: DevHub focus lifecycle

  @MainActor
  private final class RecordingWorkspaceService: WorkspaceService {
    var focusedPrefixes: [String] = []
    var currentObstacle: WorkspaceObstacle?

    func obstacle(to key: IssueKey) -> WorkspaceObstacle? { currentObstacle }

    func focusProjectConfiguration(for projectPrefix: String) {
      focusedPrefixes.append(projectPrefix)
    }

    func status(of key: IssueKey) -> String? { nil }

    func start(_ request: WorkRequest) {}
  }

  @Test @MainActor func devHubFocusWorkspaceProjectLifecycle() {
    let hub = DevHub()
    hub.focusWorkspaceProject("   ")
    hub.focusWorkspaceProject("  APP  ")

    let first = RecordingWorkspaceService()
    hub.connect(workspaces: first)
    #expect(first.focusedPrefixes == ["APP"])

    hub.focusWorkspaceProject("WEB")
    #expect(first.focusedPrefixes == ["APP", "WEB"])

    hub.disconnectWorkspaces()
    hub.focusWorkspaceProject("API")
    hub.clearPendingWorkspaceFocus()

    let second = RecordingWorkspaceService()
    hub.connect(workspaces: second)
    #expect(second.focusedPrefixes.isEmpty)

    hub.disconnectWorkspaces()
    hub.focusWorkspaceProject("OPS")
    hub.disconnectWorkspaces()

    let third = RecordingWorkspaceService()
    hub.connect(workspaces: third)
    #expect(third.focusedPrefixes.isEmpty)
  }

  // MARK: Text and JSON

  @Test func removesInvisibleCharactersFromUntrustedText() {
    #expect(
      "rm \u{202E}txt.exe\u{1B}[31m\u{200B}\n\tok".sanitizedForDisplay == "rm txt.exe[31m\n\tok")
    #expect("👩‍💻".sanitizedForDisplay == "👩‍💻")
    #expect("abcdef".truncated(to: 3) == "abc…")
    #expect("abc".truncated(to: 3) == "abc")
  }

  @Test func jsonKeepsNumbersAndBooleansApart() throws {
    let text = #"{"a":[1,1.5,true,null,"x/y"],"b":9007199254740993}"#
    let json = try #require(JSONValue(parsing: text))
    #expect(json.text() == text)
    #expect(json["a"]?.arrayValue?.first?.boolValue == nil)
    #expect(json["missing"] == nil)
    #expect(JSONValue(parsing: "{") == nil)
    #expect(JSONValue(parsing: "{} {}") == nil)
  }

  @Test func refusesDeepNestingBeforeItCanOverflowTheStack() {
    func nested(_ depth: Int) -> String {
      String(repeating: #"{"[\"":"#, count: depth) + "1" + String(repeating: "}", count: depth)
    }
    let deepest = nested(JSONValue.maximumDepth)
    #expect(JSONValue(parsing: deepest)?.text() == deepest)
    #expect(JSONValue(parsing: nested(JSONValue.maximumDepth + 1)) == nil)
    #expect(JSONValue(parsing: nested(100_000)) == nil)
    #expect(throws: DecodingError.self) {
      try JSONDecoder().decode(JSONValue.self, from: Data(nested(JSONValue.maximumDepth + 1).utf8))
    }
    let brackets = String(repeating: "[", count: 1000)
    #expect(JSONValue(parsing: "\"\(brackets)\"") == .string(brackets))
  }

  @Test func inMemoryKeychainKeepsAccountsApart() async throws {
    let keychain: any KeychainStore = InMemoryKeychain()
    let first = KeychainItem(service: "s", account: "a")
    let second = KeychainItem(service: "s", account: "b")
    try await keychain.setSecret("1", for: first)
    try await keychain.setSecret("2", for: first)
    #expect(try await keychain.secret(for: first) == "2")
    #expect(try await keychain.secret(for: second) == nil)
    try await keychain.removeSecret(for: first)
    try await keychain.removeSecret(for: first)
    #expect(try await keychain.secret(for: first) == nil)
  }
}
