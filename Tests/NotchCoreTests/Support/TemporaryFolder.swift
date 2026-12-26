import Foundation

/// A real folder that disappears together with the test.
final class TemporaryFolder: Sendable {
  let url: URL

  init() throws {
    // Resolved, because the temporary directory of macOS is behind a symbolic link.
    url = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
      .appending(component: "NotchHubTests-\(UUID().uuidString)", directoryHint: .isDirectory)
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

  /// Sorted names of everything directly inside `path`, hidden files included.
  func names(in path: String = "") throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: url.appending(path: path).path).sorted()
  }

  @discardableResult
  func file(_ path: String, _ text: String = "") throws -> URL {
    let file = url.appending(path: path, directoryHint: .notDirectory)
    try FileManager.default.createDirectory(
      at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: file)
    return file
  }

  func text(_ path: String) throws -> String {
    String(decoding: try Data(contentsOf: url.appending(path: path)), as: UTF8.self)
  }
}

/// Waits for work that runs outside the main actor. Gives up after about ten seconds.
@MainActor
func wait(until condition: () -> Bool) async throws {
  for _ in 0..<2000 where !condition() {
    try await Task.sleep(for: .milliseconds(5))
  }
}
