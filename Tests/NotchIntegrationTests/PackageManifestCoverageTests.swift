import Foundation
import Testing

@Suite("PackageManifestCoverage")
struct PackageManifestCoverageTests {
  private static let sharedPluginLibraries: Set<String> = ["PluginKeychain", "PluginMediaCore"]

  private static let repositoryRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()

  private func diskPlugins() throws -> [String] {
    let sourcesURL = Self.repositoryRoot.appending(path: "Sources", directoryHint: .isDirectory)
    return try FileManager.default.contentsOfDirectory(atPath: sourcesURL.path)
      .filter { name in
        guard name.hasPrefix("Plugin"), !Self.sharedPluginLibraries.contains(name) else {
          return false
        }
        var isDirectory: ObjCBool = false
        let fullPath = sourcesURL.appending(path: name).path
        return FileManager.default.fileExists(atPath: fullPath, isDirectory: &isDirectory)
          && isDirectory.boolValue
      }
      .sorted()
  }

  private func manifestPlugins() throws -> [String] {
    let packageURL = Self.repositoryRoot.appending(path: "Package.swift")
    let contents = try String(contentsOf: packageURL, encoding: .utf8)
    let regex = #/let pluginNames:\s*\[String\]\s*=\s*\[(?s)(.*?)\]/#
    let match = try #require(contents.firstMatch(of: regex), "Could not locate pluginNames array")
    return match.1.matches(of: #/"(Plugin[A-Za-z0-9_]+)"/#).map { String($0.1) }
  }

  @Test func manifestDoesNotScanFilesystem() throws {
    let packageURL = Self.repositoryRoot.appending(path: "Package.swift")
    let contents = try String(contentsOf: packageURL, encoding: .utf8)
    #expect(!contents.contains("import Foundation"))
    #expect(!contents.contains("FileManager"))
    #expect(!contents.contains("contentsOfDirectory"))
  }

  @Test func manifestListsEveryBuiltInPluginExactlyOnceAndSorted() throws {
    let onDisk = try diskPlugins()
    let inManifest = try manifestPlugins()

    #expect(onDisk.count == 48)
    #expect(inManifest.count == 48)
    #expect(inManifest == inManifest.sorted())
    #expect(Set(inManifest).count == inManifest.count)

    let missingFromManifest = Set(onDisk).subtracting(inManifest).sorted()
    let missingFromDisk = Set(inManifest).subtracting(onDisk).sorted()
    #expect(missingFromManifest.isEmpty, "Missing from Package.swift: \(missingFromManifest)")
    #expect(
      missingFromDisk.isEmpty,
      "Listed in Package.swift but missing on disk: \(missingFromDisk)")
  }

  @Test func builtInPluginsImportsAndRegistersEveryPlugin() throws {
    let builtInURL = Self.repositoryRoot.appending(
      path: "Sources/NotchRigApp/BuiltInPlugins.swift")
    let contents = try String(contentsOf: builtInURL, encoding: .utf8)
    let onDisk = try diskPlugins()

    let importedPlugins = Set(
      contents.matches(of: #/(?m)^import (Plugin[A-Za-z0-9_]+)\s*$/#).map { String($0.1) }
    ).subtracting(Self.sharedPluginLibraries)
    let missingImports = Set(onDisk).subtracting(importedPlugins).sorted()
    let extraImports = importedPlugins.subtracting(onDisk).sorted()
    #expect(missingImports.isEmpty, "Missing import in BuiltInPlugins.swift: \(missingImports)")
    #expect(extraImports.isEmpty, "Unexpected import in BuiltInPlugins.swift: \(extraImports)")

    let registeredTypes = contents.matches(
      of: #/try hub\.plugins\.register\(([A-Za-z0-9_]+)\.self\)/#
    ).map { String($0.1) }
    #expect(registeredTypes.count == 48)
    #expect(Set(registeredTypes).count == 48)

    for pluginName in onDisk {
      let expectedType = String(pluginName.dropFirst("Plugin".count)) + "Plugin"
      #expect(
        registeredTypes.contains(expectedType),
        "\(pluginName) expected registration of \(expectedType) in BuiltInPlugins.swift")
    }
  }
}
