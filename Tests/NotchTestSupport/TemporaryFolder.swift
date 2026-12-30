import Foundation
import Testing

/// A real folder that disappears together with the test.
public final class TemporaryFolder: Sendable {
  public let url: URL

  public init() throws {
    // Resolved, because the temporary directory of macOS is behind a symbolic link.
    url = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
      .appending(component: "NotchRigTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  }

  deinit {
    try? FileManager.default.removeItem(at: url)
  }

  public func path(_ relativePath: String) -> String {
    url.appending(path: relativePath).path(percentEncoded: false)
  }

  public func write(_ text: String, to relativePath: String, isExecutable: Bool = false) throws {
    let file = url.appending(path: relativePath)
    try FileManager.default.createDirectory(
      at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    guard isExecutable else { return try Data(text.utf8).write(to: file) }

    // Linux refuses to start a file that any process has open for writing. A process forked by a
    // parallel test could inherit such a descriptor from here, but not from a separate `install`.
    let source = file.appendingPathExtension("source.\(UUID().uuidString)")
    try Data(text.utf8).write(to: source)
    defer { try? FileManager.default.removeItem(at: source) }
    // Not `waitUntilExit`: it runs a nested run loop, which would run other tests' main-actor jobs
    // out of turn.
    let exited = DispatchSemaphore(value: 0)
    let install = try Process.run(
      URL(filePath: "/usr/bin/install"),
      arguments: ["-m", "755", "--", source.path(percentEncoded: false), path(relativePath)]
    ) { _ in exited.signal() }
    exited.wait()
    try #require(install.terminationReason == .exit && install.terminationStatus == 0)
  }

  public func exists(_ relativePath: String) -> Bool {
    FileManager.default.fileExists(atPath: path(relativePath))
  }

  /// Sorted names of everything directly inside `path`, hidden files included.
  public func names(in path: String = "") throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: url.appending(path: path).path).sorted()
  }

  @discardableResult
  public func file(_ path: String, _ text: String = "") throws -> URL {
    let file = url.appending(path: path, directoryHint: .notDirectory)
    try FileManager.default.createDirectory(
      at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: file)
    return file
  }

  public func text(_ path: String) throws -> String {
    String(decoding: try Data(contentsOf: url.appending(path: path)), as: UTF8.self)
  }
}

/// Waits for work that runs outside the main actor. Gives up after about ten seconds.
@MainActor
public func wait(until condition: () -> Bool) async throws {
  for _ in 0..<2000 where !condition() {
    try await Task.sleep(for: .milliseconds(5))
  }
}
