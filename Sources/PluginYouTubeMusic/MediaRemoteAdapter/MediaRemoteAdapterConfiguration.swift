import Foundation
import PluginMediaCore

/// Validation failures for `ungive/mediaremote-adapter` executable, script, and framework paths.
public enum MediaRemoteAdapterValidationError: Error, Equatable, Sendable {
  case notConfigured
  case invalidPerl(String)
  case invalidScript(String)
  case invalidFramework(String)

  public var message: String {
    switch self {
    case .notConfigured:
      "MediaRemote adapter paths are not configured."
    case .invalidPerl(let reason):
      reason
    case .invalidScript(let reason):
      reason
    case .invalidFramework(let reason):
      reason
    }
  }
}

/// Validated invocation configuration for `ungive/mediaremote-adapter`.
///
/// `scriptPath` and `frameworkPath` hold the canonical (symlink-resolved) paths that were
/// inspected, so the process launched later runs exactly what was validated.
public struct MediaRemoteAdapterConfiguration: Equatable, Sendable {
  public static let defaultPerlPath = "/usr/bin/perl"
  public static let maximumSeekSeconds: Double = 500_000

  public let perlURL: URL
  public let scriptPath: String
  public let frameworkPath: String

  public var streamArguments: [String] {
    [scriptPath, frameworkPath, "stream", "--no-diff"]
  }

  public var getArguments: [String] {
    [scriptPath, frameworkPath, "get"]
  }

  public func commandArguments(for command: PlaybackCommand) -> [String] {
    switch command {
    case .play:
      return [scriptPath, frameworkPath, "send", "0"]
    case .pause:
      return [scriptPath, frameworkPath, "send", "1"]
    case .next:
      return [scriptPath, frameworkPath, "send", "4"]
    case .previous:
      return [scriptPath, frameworkPath, "send", "5"]
    case .seek(let elapsed):
      let microseconds: Int64
      if elapsed.isFinite, elapsed > 0 {
        let clampedSeconds = min(elapsed, Self.maximumSeekSeconds)
        microseconds = Int64((clampedSeconds * 1_000_000).rounded())
      } else {
        microseconds = 0
      }
      return [scriptPath, frameworkPath, "seek", String(microseconds)]
    }
  }

  /// Validates explicit `perlPath`, `scriptPath`, and `frameworkPath` without executing anything.
  public static func validate(
    scriptPath: String,
    frameworkPath: String,
    perlPath: String = defaultPerlPath,
    fileManager: FileManager = .default
  ) -> Result<MediaRemoteAdapterConfiguration, MediaRemoteAdapterValidationError> {
    let trimmedScript = scriptPath.trimmingCharacters(in: .whitespacesAndNewlines)
    let trimmedFramework = frameworkPath.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmedScript.isEmpty, trimmedFramework.isEmpty {
      return .failure(.notConfigured)
    }

    let trimmedPerl = perlPath.trimmingCharacters(in: .whitespacesAndNewlines)
    let perlURL: URL
    do {
      perlURL = try inspect(
        rawPath: trimmedPerl, label: "Perl", kind: .executableFile, fileManager)
    } catch {
      return .failure(.invalidPerl(Self.reason(of: error)))
    }

    let scriptURL: URL
    do {
      scriptURL = try inspect(
        rawPath: trimmedScript, label: "Adapter script", kind: .readableFile, fileManager)
    } catch {
      return .failure(.invalidScript(Self.reason(of: error)))
    }

    let frameworkURL: URL
    do {
      frameworkURL = try inspect(
        rawPath: trimmedFramework, label: "MediaRemoteAdapter.framework", kind: .directory,
        fileManager)
    } catch {
      return .failure(.invalidFramework(Self.reason(of: error)))
    }
    if let reason = validateFrameworkBinary(at: frameworkURL, fileManager: fileManager) {
      return .failure(.invalidFramework(reason))
    }

    return .success(
      MediaRemoteAdapterConfiguration(
        perlURL: perlURL,
        scriptPath: scriptURL.path,
        frameworkPath: frameworkURL.path
      )
    )
  }

  private struct Rejection: Error {
    let reason: String
  }

  private static func reason(of error: any Error) -> String {
    (error as? Rejection)?.reason ?? "Path could not be validated."
  }

  private enum ItemKind {
    case executableFile
    case readableFile
    case directory
  }

  private static func validateRawPath(_ path: String, label: String) -> String? {
    guard !path.isEmpty else {
      return "\(label) path is required."
    }
    if path.utf8.contains(where: { $0 < 0x20 || $0 == 0x7F }) {
      return "\(label) path contains invalid control characters."
    }
    guard path.hasPrefix("/") else {
      return "\(label) path must be absolute."
    }
    if path.split(separator: "/").contains("..") {
      return "\(label) path cannot contain '..' components."
    }
    return nil
  }

  /// Resolves `rawPath` to its canonical location and verifies the item and its parent directory
  /// are of the expected kind, owned by the current user or root, and not writable by others.
  private static func inspect(
    rawPath: String,
    label: String,
    kind: ItemKind,
    _ fileManager: FileManager
  ) throws -> URL {
    if let reason = validateRawPath(rawPath, label: label) {
      throw Rejection(reason: reason)
    }
    let resolvedURL = URL(fileURLWithPath: rawPath).standardizedFileURL.resolvingSymlinksInPath()
    let resolvedPath = resolvedURL.path
    if kind == .directory, resolvedURL.pathExtension.lowercased() != "framework" {
      throw Rejection(reason: "\(label) path must resolve to a .framework directory.")
    }
    var isDirectory: ObjCBool = false
    guard fileManager.fileExists(atPath: resolvedPath, isDirectory: &isDirectory) else {
      throw Rejection(reason: "\(label) does not exist.")
    }
    guard let attributes = try? fileManager.attributesOfItem(atPath: resolvedPath) else {
      throw Rejection(reason: "\(label) cannot be inspected.")
    }
    let type = attributes[.type] as? FileAttributeType
    switch kind {
    case .directory:
      guard isDirectory.boolValue, type == .typeDirectory else {
        throw Rejection(reason: "\(label) must be a directory.")
      }
      guard fileManager.isReadableFile(atPath: resolvedPath) else {
        throw Rejection(reason: "\(label) is not readable.")
      }
    case .readableFile:
      guard !isDirectory.boolValue, type == .typeRegular else {
        throw Rejection(reason: "\(label) must be a regular file.")
      }
      guard fileManager.isReadableFile(atPath: resolvedPath) else {
        throw Rejection(reason: "\(label) is not readable.")
      }
    case .executableFile:
      guard !isDirectory.boolValue, type == .typeRegular else {
        throw Rejection(reason: "\(label) must be a regular file.")
      }
      guard fileManager.isExecutableFile(atPath: resolvedPath) else {
        throw Rejection(reason: "\(label) is not executable.")
      }
    }
    if let reason = trustFailure(attributes, label: label) {
      throw Rejection(reason: reason)
    }

    let parentPath = resolvedURL.deletingLastPathComponent().path
    guard let parentAttributes = try? fileManager.attributesOfItem(atPath: parentPath) else {
      throw Rejection(reason: "\(label) parent directory cannot be inspected.")
    }
    if let reason = trustFailure(parentAttributes, label: "\(label) parent directory") {
      throw Rejection(reason: reason)
    }
    return resolvedURL
  }

  /// `perl` loads `<framework>/MediaRemoteAdapter` into its own process, so the binary is checked
  /// with the same trust rules as the script.
  private static func validateFrameworkBinary(
    at frameworkURL: URL,
    fileManager: FileManager
  ) -> String? {
    let stem = frameworkURL.deletingPathExtension().lastPathComponent
    let binaryPath =
      frameworkURL.appending(path: stem, directoryHint: .notDirectory)
      .resolvingSymlinksInPath().path
    var isDirectory: ObjCBool = false
    guard fileManager.fileExists(atPath: binaryPath, isDirectory: &isDirectory),
      !isDirectory.boolValue
    else {
      return "MediaRemoteAdapter.framework does not contain its \(stem) binary."
    }
    guard let attributes = try? fileManager.attributesOfItem(atPath: binaryPath),
      (attributes[.type] as? FileAttributeType) == .typeRegular
    else {
      return "MediaRemoteAdapter.framework binary must be a regular file."
    }
    if let reason = trustFailure(attributes, label: "MediaRemoteAdapter.framework binary") {
      return reason
    }
    let parent = URL(fileURLWithPath: binaryPath).deletingLastPathComponent().path
    guard let parentAttributes = try? fileManager.attributesOfItem(atPath: parent) else {
      return "MediaRemoteAdapter.framework binary directory cannot be inspected."
    }
    return trustFailure(parentAttributes, label: "MediaRemoteAdapter.framework binary directory")
  }

  /// Rejects items that someone other than the current user or root could modify.
  private static func trustFailure(
    _ attributes: [FileAttributeKey: Any],
    label: String
  ) -> String? {
    guard let owner = (attributes[.ownerAccountID] as? NSNumber)?.uint32Value,
      owner == getuid() || owner == 0
    else {
      return "\(label) must be owned by the current user or root."
    }
    guard let permissions = (attributes[.posixPermissions] as? NSNumber)?.intValue,
      permissions & 0o022 == 0
    else {
      return "\(label) must not be writable by group or others."
    }
    return nil
  }
}
