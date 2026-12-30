import Foundation
import NotchCore
import NotchPluginSDK
import NotchTestSupport
import Testing

@Suite("ExternalPluginDiscovery")
struct ExternalPluginDiscoveryTests {
  private func manifestJSON(
    id: String = "com.example.valid",
    sdkVersion: String = "1.0.0",
    executable: String = "run.sh"
  ) -> String {
    """
    {
      "id": "\(id)",
      "name": "Plugin \(id)",
      "summary": "Test plugin",
      "category": "developer",
      "systemImage": "terminal",
      "version": "1.0.0",
      "sdkVersion": "\(sdkVersion)",
      "executable": "\(executable)",
      "permissions": []
    }
    """
  }

  @Test("Missing plugins directory returns empty result cleanly")
  func missingDirectory() {
    let missing = FileManager.default.temporaryDirectory
      .appending(path: "NotchRig-NonExistent-\(UUID().uuidString)", directoryHint: .isDirectory)
    let result = ExternalPluginDiscovery.scan(directory: missing)
    #expect(result.plugins.isEmpty)
    #expect(result.errors.isEmpty)
  }

  @Test("Discovers valid bundle alongside invalid manifest error and computes SHA-256")
  func validAlongsideInvalid() throws {
    let folder = try TemporaryFolder()
    try folder.write(
      manifestJSON(id: "com.example.good"),
      to: "plugins/Good.notchplugin/manifest.json"
    )
    try folder.write(
      "#!/bin/sh\necho hi\n",
      to: "plugins/Good.notchplugin/run.sh",
      isExecutable: true
    )

    try folder.write("{ not json", to: "plugins/Broken.notchplugin/manifest.json")

    let result = ExternalPluginDiscovery.scan(
      directory: folder.url.appending(path: "plugins", directoryHint: .isDirectory),
      currentSDKVersion: NotchPluginSDKVersion(major: 1, minor: 0, patch: 0)
    )

    #expect(result.plugins.count == 1)
    #expect(result.plugins.first?.id == PluginID("com.example.good"))
    #expect(result.plugins.first?.executableSHA256.count == 64)

    #expect(result.errors.count == 1)
    #expect(result.errors.first?.bundleName == "Broken.notchplugin")
  }

  @Test("Rejects bundle symlink escaping root directory")
  func rejectsEscapingBundleSymlink() throws {
    let folder = try TemporaryFolder()
    try folder.write(
      manifestJSON(id: "com.example.outside"),
      to: "outside/Outside.notchplugin/manifest.json"
    )
    try folder.write(
      "#!/bin/sh\n",
      to: "outside/Outside.notchplugin/run.sh",
      isExecutable: true
    )

    let pluginsDir = folder.url.appending(path: "plugins", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: pluginsDir, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
      at: pluginsDir.appending(path: "Linked.notchplugin"),
      withDestinationURL: folder.url.appending(path: "outside/Outside.notchplugin")
    )

    let result = ExternalPluginDiscovery.scan(directory: pluginsDir)
    #expect(result.plugins.isEmpty)
    #expect(result.errors.count == 1)
    #expect(result.errors.first?.kind == .bundleEscapesRoot)
  }

  @Test("Rejects executable symlink escaping bundle directory")
  func rejectsEscapingExecutableSymlink() throws {
    let folder = try TemporaryFolder()
    try folder.write("#!/bin/sh\n", to: "secret.sh", isExecutable: true)
    try folder.write(
      manifestJSON(id: "com.example.escape"),
      to: "plugins/Escape.notchplugin/manifest.json"
    )
    let bundleURL = folder.url.appending(
      path: "plugins/Escape.notchplugin", directoryHint: .isDirectory)
    try FileManager.default.createSymbolicLink(
      at: bundleURL.appending(path: "run.sh"),
      withDestinationURL: folder.url.appending(path: "secret.sh")
    )

    let result = ExternalPluginDiscovery.scan(
      directory: folder.url.appending(path: "plugins", directoryHint: .isDirectory))
    #expect(result.plugins.isEmpty)
    #expect(result.errors.count == 1)
    #expect(result.errors.first?.kind == .executableEscapesBundle)
  }

  @Test("Rejects non-executable, missing executable, incompatible SDK, and duplicate ID")
  func rejectsOtherBadBundles() throws {
    let folder = try TemporaryFolder()
    let pluginsDir = folder.url.appending(path: "plugins", directoryHint: .isDirectory)

    // Non-executable file
    try folder.write(
      manifestJSON(id: "com.example.noexec"),
      to: "plugins/NoExec.notchplugin/manifest.json"
    )
    try folder.write("echo nope", to: "plugins/NoExec.notchplugin/run.sh", isExecutable: false)

    // Missing executable
    try folder.write(
      manifestJSON(id: "com.example.missing"),
      to: "plugins/Missing.notchplugin/manifest.json"
    )

    // Incompatible SDK
    try folder.write(
      manifestJSON(id: "com.example.futuresdk", sdkVersion: "2.0.0"),
      to: "plugins/Future.notchplugin/manifest.json"
    )
    try folder.write("#!/bin/sh\n", to: "plugins/Future.notchplugin/run.sh", isExecutable: true)

    // Duplicate ID (A and B)
    try folder.write(
      manifestJSON(id: "com.example.dup"),
      to: "plugins/DupA.notchplugin/manifest.json"
    )
    try folder.write("#!/bin/sh\n", to: "plugins/DupA.notchplugin/run.sh", isExecutable: true)
    try folder.write(
      manifestJSON(id: "com.example.dup"),
      to: "plugins/DupB.notchplugin/manifest.json"
    )
    try folder.write("#!/bin/sh\n", to: "plugins/DupB.notchplugin/run.sh", isExecutable: true)

    let result = ExternalPluginDiscovery.scan(
      directory: pluginsDir,
      currentSDKVersion: NotchPluginSDKVersion(major: 1, minor: 0, patch: 0)
    )

    #expect(result.plugins.map(\.id) == [PluginID("com.example.dup")])
    let kinds = Set(result.errors.map(\.kind))
    #expect(kinds.contains(.executableNotRunnable))
    #expect(kinds.contains(.missingExecutable))
    #expect(kinds.contains(.incompatibleSDK(required: "2.0.0", current: "1.0.0")))
    #expect(kinds.contains(.duplicateID(PluginID("com.example.dup"))))
  }

  @Test("Rejects bundles whose identifier collides with a reserved built-in plugin ID")
  func rejectsReservedBuiltInID() throws {
    let folder = try TemporaryFolder()
    let pluginsDir = folder.url.appending(path: "plugins", directoryHint: .isDirectory)
    try folder.write(
      manifestJSON(id: "com.notchrig.timers"),
      to: "plugins/Spoof.notchplugin/manifest.json"
    )
    try folder.write("#!/bin/sh\n", to: "plugins/Spoof.notchplugin/run.sh", isExecutable: true)

    let result = ExternalPluginDiscovery.scan(
      directory: pluginsDir,
      currentSDKVersion: NotchPluginSDKVersion(major: 1, minor: 0, patch: 0),
      reservedIDs: [PluginID("com.notchrig.timers")]
    )

    #expect(result.plugins.isEmpty)
    #expect(result.errors.count == 1)
    #expect(result.errors.first?.kind == .reservedID(PluginID("com.notchrig.timers")))
  }
}
