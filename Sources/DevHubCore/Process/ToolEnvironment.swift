import Foundation

/// Finds command-line tools and builds their environment.
///
/// An app started from Finder gets only the system `PATH`, so tools from Homebrew or npm would
/// not be found. Asking a login shell would run the user's shell scripts; a fixed list of folders,
/// extended in Settings, does not.
public struct ToolEnvironment: Hashable, Sendable {
  private static let commonDirectories = [
    "~/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "~/.bun/bin", "~/.volta/bin",
    "~/.npm-global/bin", "~/Library/pnpm", "/usr/bin", "/bin", "/usr/sbin", "/sbin",
  ]

  public let searchPath: [String]
  public let variables: [String: String]

  /// - Parameters:
  ///   - extraDirectories: Searched first. A leading `~` is expanded.
  ///   - inherited: Defaults to the app's own environment.
  public init(
    extraDirectories: [String] = [],
    inherited: [String: String] = ProcessInfo.processInfo.environment
  ) {
    let inheritedPath = (inherited["PATH"] ?? "").split(separator: ":").map(String.init)
    var seen: Set<String> = []
    // Relative entries would let a file inside a repository pose as a tool.
    searchPath = (extraDirectories + inheritedPath + Self.commonDirectories)
      .map { ($0 as NSString).expandingTildeInPath }
      .filter {
        $0.hasPrefix("/") && !$0.contains(":") && !$0.utf8.contains(0) && seen.insert($0).inserted
      }
    variables =
      inherited
      .filter { !Self.redirectsGit($0.key) }
      .merging(["PATH": searchPath.joined(separator: ":")]) { _, new in new }
  }

  /// Resolves a bare name such as `git`, or an absolute path, to an executable file.
  public func locate(_ tool: String) throws(ProcessError) -> URL {
    guard !tool.isEmpty, !tool.utf8.contains(0) else { throw .executableNotFound(tool) }
    let path = (tool as NSString).expandingTildeInPath
    let candidates =
      path.hasPrefix("/") ? [path] : tool.contains("/") ? [] : searchPath.map { "\($0)/\(tool)" }
    guard let match = candidates.first(where: Self.isExecutableFile) else {
      throw .executableNotFound(tool)
    }
    return URL(filePath: match, directoryHint: .notDirectory)
  }

  public func command(
    _ tool: String,
    _ arguments: [String],
    in directory: URL? = nil,
    adding extraVariables: [String: String] = [:]
  ) throws(ProcessError) -> ProcessCommand {
    ProcessCommand(
      executable: try locate(tool),
      arguments: arguments,
      directory: directory,
      environment: variables.merging(extraVariables) { _, new in new }
    )
  }

  /// These variables would make Git work on another repository or with injected settings.
  private static func redirectsGit(_ variable: String) -> Bool {
    let names = [
      "GIT_DIR", "GIT_WORK_TREE", "GIT_COMMON_DIR", "GIT_INDEX_FILE", "GIT_OBJECT_DIRECTORY",
      "GIT_ALTERNATE_OBJECT_DIRECTORIES", "GIT_NAMESPACE", "GIT_PREFIX",
    ]
    return names.contains(variable) || variable.hasPrefix("GIT_CONFIG")
  }

  private static func isExecutableFile(_ path: String) -> Bool {
    var isDirectory: ObjCBool = false
    return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
      && !isDirectory.boolValue && FileManager.default.isExecutableFile(atPath: path)
  }
}
