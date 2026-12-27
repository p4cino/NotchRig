import Foundation
import NotchPluginSDK

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif

/// Filesystem operations needed to discover and verify `.notchplugin` bundles safely.
public protocol ExternalPluginFileSystem: Sendable {
  func directoryExists(at url: URL) -> Bool
  func listDirectory(at url: URL) throws -> [URL]
  func resolveSymlinks(at url: URL) -> URL
  func readData(at url: URL, maxBytes: Int) throws -> Data
  func isRegularFile(at url: URL) -> Bool
  func isExecutableFile(at url: URL) -> Bool
  func sha256Hex(at url: URL) throws -> String
}

/// Production filesystem implementation backed by `FileManager`, POSIX `realpath`, and streaming
/// SHA-256 hashing.
public struct SystemExternalPluginFileSystem: ExternalPluginFileSystem {
  public init() {}

  public func directoryExists(at url: URL) -> Bool {
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
      return false
    }
    return isDirectory.boolValue
  }

  public func listDirectory(at url: URL) throws -> [URL] {
    try FileManager.default.contentsOfDirectory(
      at: url,
      includingPropertiesForKeys: nil,
      options: [.skipsHiddenFiles]
    )
  }

  public func resolveSymlinks(at url: URL) -> URL {
    let resolved = url.path.withCString { pathPtr -> String? in
      guard let raw = realpath(pathPtr, nil) else { return nil }
      defer { free(raw) }
      return String(cString: raw)
    }
    guard let resolved else {
      return url.standardizedFileURL.resolvingSymlinksInPath()
    }
    return URL(fileURLWithPath: resolved)
  }

  public func readData(at url: URL, maxBytes: Int) throws -> Data {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    let data = try handle.read(upToCount: maxBytes + 1) ?? Data()
    return data
  }

  public func isRegularFile(at url: URL) -> Bool {
    guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey]) else {
      return false
    }
    return values.isRegularFile == true
  }

  public func isExecutableFile(at url: URL) -> Bool {
    FileManager.default.isExecutableFile(atPath: url.path)
  }

  public func sha256Hex(at url: URL) throws -> String {
    try ExternalPluginSHA256.hexDigest(ofFileAt: url)
  }
}

/// A validated `.notchplugin` bundle discovered on disk.
public struct DiscoveredExternalPlugin: Identifiable, Hashable, Sendable {
  public let manifest: ExternalPluginManifest
  public let bundleURL: URL
  public let executableURL: URL
  public let executableSHA256: String

  public var id: PluginID { manifest.id }

  public var sdkManifest: PluginManifest { manifest.toPluginManifest() }

  public init(
    manifest: ExternalPluginManifest,
    bundleURL: URL,
    executableURL: URL,
    executableSHA256: String
  ) {
    self.manifest = manifest
    self.bundleURL = bundleURL
    self.executableURL = executableURL
    self.executableSHA256 = executableSHA256.lowercased()
  }
}

/// Per-bundle error reported during discovery without aborting the scan of other bundles.
public struct ExternalPluginDiscoveryError: Identifiable, Hashable, Sendable {
  public enum Kind: Hashable, Sendable {
    case bundleEscapesRoot
    case missingManifest
    case manifestEscapesBundle
    case invalidManifest(String)
    case incompatibleSDK(required: String, current: String)
    case executableEscapesBundle
    case missingExecutable
    case executableNotRunnable
    case digestFailed(String)
    case duplicateID(PluginID)
    case reservedID(PluginID)
    case readFailed(String)
  }

  public let bundleName: String
  public let bundleURL: URL
  public let kind: Kind
  public let message: String

  public var id: String { "\(bundleName):\(message)" }

  public init(bundleName: String, bundleURL: URL, kind: Kind, message: String) {
    self.bundleName = bundleName
    self.bundleURL = bundleURL
    self.kind = kind
    self.message = message
  }
}

/// Outcome of scanning the external plugins directory.
public struct ExternalPluginDiscoveryResult: Equatable, Sendable {
  public let plugins: [DiscoveredExternalPlugin]
  public let errors: [ExternalPluginDiscoveryError]

  public init(plugins: [DiscoveredExternalPlugin], errors: [ExternalPluginDiscoveryError]) {
    self.plugins = plugins
    self.errors = errors
  }
}

/// Scans a configured directory for `*.notchplugin` bundles and enforces manifest, SDK version,
/// executable permission, SHA-256 digest, and symlink-containment checks.
public enum ExternalPluginDiscovery {
  public static let bundleExtension = "notchplugin"
  public static let manifestFileName = "manifest.json"

  public static func scan(
    directory rootURL: URL,
    fileSystem: any ExternalPluginFileSystem = SystemExternalPluginFileSystem(),
    currentSDKVersion: NotchPluginSDKVersion = .current,
    reservedIDs: Set<PluginID> = []
  ) -> ExternalPluginDiscoveryResult {
    let canonicalRoot = fileSystem.resolveSymlinks(at: rootURL)
    guard fileSystem.directoryExists(at: canonicalRoot) else {
      return ExternalPluginDiscoveryResult(plugins: [], errors: [])
    }

    let entries: [URL]
    do {
      entries = try fileSystem.listDirectory(at: canonicalRoot)
        .filter { $0.pathExtension == bundleExtension }
        .sorted { $0.lastPathComponent < $1.lastPathComponent }
    } catch {
      return ExternalPluginDiscoveryResult(
        plugins: [],
        errors: [
          ExternalPluginDiscoveryError(
            bundleName: canonicalRoot.lastPathComponent,
            bundleURL: canonicalRoot,
            kind: .readFailed(error.localizedDescription),
            message: "Could not read plugins folder: \(error.localizedDescription)"
          )
        ]
      )
    }

    var discovered: [DiscoveredExternalPlugin] = []
    var seenIDs: Set<PluginID> = []
    var errors: [ExternalPluginDiscoveryError] = []

    for candidate in entries {
      let bundleName = candidate.lastPathComponent
      let canonicalBundle = fileSystem.resolveSymlinks(at: candidate)

      guard isStrictlyContained(child: canonicalBundle, within: canonicalRoot) else {
        errors.append(
          ExternalPluginDiscoveryError(
            bundleName: bundleName,
            bundleURL: candidate,
            kind: .bundleEscapesRoot,
            message: "Bundle resolves outside the ExternalPlugins directory."
          )
        )
        continue
      }

      guard fileSystem.directoryExists(at: canonicalBundle) else {
        errors.append(
          ExternalPluginDiscoveryError(
            bundleName: bundleName,
            bundleURL: candidate,
            kind: .missingManifest,
            message: "Bundle is not a directory."
          )
        )
        continue
      }

      let manifestCandidate = canonicalBundle.appendingPathComponent(manifestFileName)
      let canonicalManifest = fileSystem.resolveSymlinks(at: manifestCandidate)
      guard isStrictlyContained(child: canonicalManifest, within: canonicalBundle) else {
        errors.append(
          ExternalPluginDiscoveryError(
            bundleName: bundleName,
            bundleURL: candidate,
            kind: .manifestEscapesBundle,
            message: "manifest.json resolves outside the plugin bundle."
          )
        )
        continue
      }

      guard fileSystem.isRegularFile(at: canonicalManifest) else {
        errors.append(
          ExternalPluginDiscoveryError(
            bundleName: bundleName,
            bundleURL: candidate,
            kind: .missingManifest,
            message: "Missing manifest.json."
          )
        )
        continue
      }

      let manifestData: Data
      do {
        manifestData = try fileSystem.readData(
          at: canonicalManifest, maxBytes: ExternalPluginManifest.maxManifestBytes)
      } catch {
        errors.append(
          ExternalPluginDiscoveryError(
            bundleName: bundleName,
            bundleURL: candidate,
            kind: .readFailed(error.localizedDescription),
            message: "Failed to read manifest.json: \(error.localizedDescription)"
          )
        )
        continue
      }

      let manifest: ExternalPluginManifest
      do {
        manifest = try ExternalPluginManifest.decodeAndValidate(
          from: manifestData, currentSDKVersion: currentSDKVersion)
      } catch .incompatibleSDK(let required, let current) {
        errors.append(
          ExternalPluginDiscoveryError(
            bundleName: bundleName,
            bundleURL: candidate,
            kind: .incompatibleSDK(required: required.description, current: current.description),
            message: "Requires SDK \(required), host provides \(current)."
          )
        )
        continue
      } catch {
        errors.append(
          ExternalPluginDiscoveryError(
            bundleName: bundleName,
            bundleURL: candidate,
            kind: .invalidManifest(error.description),
            message: error.description
          )
        )
        continue
      }

      guard !reservedIDs.contains(manifest.id) else {
        errors.append(
          ExternalPluginDiscoveryError(
            bundleName: bundleName,
            bundleURL: candidate,
            kind: .reservedID(manifest.id),
            message: "Plugin identifier '\(manifest.id)' is reserved by a built-in plugin."
          )
        )
        continue
      }

      guard !seenIDs.contains(manifest.id) else {
        errors.append(
          ExternalPluginDiscoveryError(
            bundleName: bundleName,
            bundleURL: candidate,
            kind: .duplicateID(manifest.id),
            message: "Duplicate plugin identifier '\(manifest.id)'."
          )
        )
        continue
      }

      let executableCandidate = canonicalBundle.appendingPathComponent(manifest.executable)
      let canonicalExecutable = fileSystem.resolveSymlinks(at: executableCandidate)
      guard isStrictlyContained(child: canonicalExecutable, within: canonicalBundle) else {
        errors.append(
          ExternalPluginDiscoveryError(
            bundleName: bundleName,
            bundleURL: candidate,
            kind: .executableEscapesBundle,
            message: "Executable resolves outside the plugin bundle."
          )
        )
        continue
      }

      guard fileSystem.isRegularFile(at: canonicalExecutable) else {
        errors.append(
          ExternalPluginDiscoveryError(
            bundleName: bundleName,
            bundleURL: candidate,
            kind: .missingExecutable,
            message: "Executable '\(manifest.executable)' is missing or not a regular file."
          )
        )
        continue
      }

      guard fileSystem.isExecutableFile(at: canonicalExecutable) else {
        errors.append(
          ExternalPluginDiscoveryError(
            bundleName: bundleName,
            bundleURL: candidate,
            kind: .executableNotRunnable,
            message: "Executable '\(manifest.executable)' does not have execute permission."
          )
        )
        continue
      }

      let digest: String
      do {
        digest = try fileSystem.sha256Hex(at: canonicalExecutable).lowercased()
      } catch {
        errors.append(
          ExternalPluginDiscoveryError(
            bundleName: bundleName,
            bundleURL: candidate,
            kind: .digestFailed(error.localizedDescription),
            message: "Failed to hash executable: \(error.localizedDescription)"
          )
        )
        continue
      }

      seenIDs.insert(manifest.id)
      discovered.append(
        DiscoveredExternalPlugin(
          manifest: manifest,
          bundleURL: canonicalBundle,
          executableURL: canonicalExecutable,
          executableSHA256: digest
        )
      )
    }

    return ExternalPluginDiscoveryResult(
      plugins: discovered.sorted { $0.id.rawValue < $1.id.rawValue },
      errors: errors.sorted { $0.bundleName < $1.bundleName }
    )
  }

  /// Returns `true` only when `child` is strictly inside `parent` using normalized POSIX path
  /// components.
  static func isStrictlyContained(child: URL, within parent: URL) -> Bool {
    let parentPath = normalizedDirectoryPath(parent.path)
    let childPath = normalizedFilePath(child.path)
    guard childPath.count > parentPath.count else { return false }
    return childPath.hasPrefix(parentPath)
  }

  private static func normalizedFilePath(_ path: String) -> String {
    var trimmed = path
    while trimmed.count > 1, trimmed.hasSuffix("/") {
      trimmed.removeLast()
    }
    return trimmed
  }

  private static func normalizedDirectoryPath(_ path: String) -> String {
    let file = normalizedFilePath(path)
    return file == "/" ? "/" : file + "/"
  }
}
