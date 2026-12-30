import Foundation
import NotchPluginSDK
import NotchTestSupport
import PluginKeychain
import Testing

@testable import PluginSpotify

@MainActor
private final class SpotifyStoreHost: PluginHost {
  func publish(_ activity: LiveActivity, from plugin: PluginID) {}
  func endActivity(key: String, from plugin: PluginID) {}
  func setCommands(_ commands: [PluginCommand], from plugin: PluginID) {}
}

@MainActor
struct SpotifyTokenStoreTests {
  private let host = SpotifyStoreHost()
  private let tokens = SpotifyTokens(
    clientID: spotifyTestClientID, accessToken: "a", refreshToken: "r",
    expiresAt: Date(timeIntervalSinceReferenceDate: 5000))

  private func context(permissions: Set<PluginPermission> = [.keychain]) -> PluginContext {
    PluginContext(
      manifest: PluginManifest(
        id: PluginID("dev.notchrig.spotify.test"), name: "T", summary: "T", category: .media,
        systemImage: "waveform", permissions: permissions),
      host: host, store: InMemoryStore())
  }

  @Test func roundTripsInOneKeychainItem() async throws {
    let keychain = SpotifyFakeKeychain()
    let store = KeychainSpotifyTokenStore(keychain: keychain, context: context())
    #expect(try await store.load() == nil)
    try await store.save(tokens)
    #expect(try await store.load() == tokens)
    #expect(await keychain.secrets.count == 1)
    #expect(await keychain.secrets.keys.first?.service == "dev.notchrig.spotify")
    try await store.save(nil)
    #expect(try await store.load() == nil)
    #expect(await keychain.secrets.isEmpty)
  }

  @Test func contentThatIsNotASessionCountsAsNothingStored() async throws {
    let keychain = SpotifyFakeKeychain([KeychainSpotifyTokenStore.item: "not json"])
    let store = KeychainSpotifyTokenStore(keychain: keychain, context: context())
    #expect(try await store.load() == nil)
  }

  @Test func keychainFailuresDoNotCarryTheKeychainsText() async throws {
    let keychain = SpotifyFakeKeychain()
    let store = KeychainSpotifyTokenStore(keychain: keychain, context: context())
    await keychain.failReads(true)
    await #expect(throws: SpotifyError.keychain) { try await store.load() }
    await keychain.failWrites(true)
    await #expect(throws: SpotifyError.keychain) { try await store.save(tokens) }
    await #expect(throws: SpotifyError.keychain) { try await store.save(nil) }
  }

  @Test func theKeychainPermissionMustBeDeclared() async throws {
    let keychain = SpotifyFakeKeychain()
    let store = KeychainSpotifyTokenStore(keychain: keychain, context: context(permissions: []))
    await #expect(throws: SpotifyError.keychain) { try await store.load() }
    #expect(await keychain.readCount == 0)
  }

  @Test func aDisabledPluginNeverReachesTheKeychain() async throws {
    let keychain = SpotifyFakeKeychain()
    let context = context()
    let store = KeychainSpotifyTokenStore(keychain: keychain, context: context)
    context.invalidate()
    await #expect(throws: CancellationError.self) { try await store.save(tokens) }
    await #expect(throws: CancellationError.self) { try await store.load() }
    #expect(await keychain.readCount == 0)
    #expect(await keychain.writeCount == 0)
  }
}
