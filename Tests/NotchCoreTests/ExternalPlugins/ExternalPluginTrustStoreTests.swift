import Foundation
import NotchCore
import NotchPluginSDK
import NotchTestSupport
import Testing

@Suite("ExternalPluginTrustStore")
@MainActor
struct ExternalPluginTrustStoreTests {
  private let id = PluginID("com.example.trusted")
  private let hashA = String(repeating: "a", count: 64)
  private let hashB = String(repeating: "b", count: 64)

  @Test("Plugins are untrusted and disabled by default")
  func defaultUntrusted() {
    let store = InMemoryStore()
    let trust = ExternalPluginTrustStore(store: store)
    #expect(trust.status(for: id, executableSHA256: hashA) == .untrusted)
    #expect(!trust.isTrustedAndEnabled(for: id, executableSHA256: hashA))
    #expect(!trust.setEnabled(true, for: id, currentSHA256: hashA))
  }

  @Test("Explicit trust persists across instances and toggles enabled state")
  func trustAndPersistence() {
    let store = InMemoryStore()
    let approvedDate = Date(timeIntervalSince1970: 1_700_000_000)
    let trust1 = ExternalPluginTrustStore(store: store, now: { approvedDate })

    trust1.trustAndEnable(pluginID: id, executableSHA256: hashA)
    #expect(trust1.isTrustedAndEnabled(for: id, executableSHA256: hashA))
    #expect(
      trust1.status(for: id, executableSHA256: hashA)
        == .trusted(
          ExternalPluginTrustStore.TrustRecord(
            executableSHA256: hashA, approvedAt: approvedDate, isEnabled: true)))

    // Reload from same backing store.
    let trust2 = ExternalPluginTrustStore(store: store)
    #expect(trust2.isTrustedAndEnabled(for: id, executableSHA256: hashA))

    // Disable without revoking trust.
    #expect(trust2.setEnabled(false, for: id, currentSHA256: hashA))
    #expect(!trust2.isTrustedAndEnabled(for: id, executableSHA256: hashA))
    #expect(trust2.setEnabled(true, for: id, currentSHA256: hashA))
    #expect(trust2.isTrustedAndEnabled(for: id, executableSHA256: hashA))
  }

  @Test("Executable SHA-256 change invalidates trust and persists disabled state")
  func hashChangeInvalidatesTrust() {
    let store = InMemoryStore()
    let trust = ExternalPluginTrustStore(store: store)
    trust.trustAndEnable(pluginID: id, executableSHA256: hashA)

    let changedPlugin = DiscoveredExternalPlugin(
      manifest: ExternalPluginManifest(
        id: id,
        name: "Test",
        summary: "Test",
        category: .developer,
        systemImage: "terminal",
        version: "1.0.0",
        sdkVersion: "1.0.0",
        executable: "run"
      ),
      bundleURL: URL(fileURLWithPath: "/tmp/Test.notchplugin"),
      executableURL: URL(fileURLWithPath: "/tmp/Test.notchplugin/run"),
      executableSHA256: hashB
    )

    let invalidated = trust.verifyAndInvalidateStaleTrust(against: [changedPlugin])
    #expect(invalidated == [id])
    #expect(
      trust.status(for: id, executableSHA256: hashB)
        == .trustInvalidated(previousSHA256: hashA, currentSHA256: hashB))
    #expect(!trust.isTrustedAndEnabled(for: id, executableSHA256: hashB))
    #expect(!trust.setEnabled(true, for: id, currentSHA256: hashB))

    // Even if old binary returns, persisted isEnabled is now false so it will not auto-run.
    let reloaded = ExternalPluginTrustStore(store: store)
    #expect(!reloaded.isTrustedAndEnabled(for: id, executableSHA256: hashA))
  }

  @Test("Revoking trust resets status to untrusted")
  func revokeTrust() {
    let store = InMemoryStore()
    let trust = ExternalPluginTrustStore(store: store)
    trust.trustAndEnable(pluginID: id, executableSHA256: hashA)
    trust.revoke(for: id)
    #expect(trust.status(for: id, executableSHA256: hashA) == .untrusted)
    #expect(!trust.isTrustedAndEnabled(for: id, executableSHA256: hashA))
  }
}
