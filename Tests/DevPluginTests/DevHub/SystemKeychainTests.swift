#if os(macOS)
  import DevHubCore
  import Foundation
  import Testing

  /// Uses the real login keychain, with a service name of its own that is removed afterwards.
  struct SystemKeychainTests {
    @Test func storesReplacesAndRemovesASecret() async throws {
      let keychain = SystemKeychain()
      let item = KeychainItem(service: "dev.notchhub.tests.\(UUID().uuidString)", account: "a@b.c")
      do {
        #expect(try await keychain.secret(for: item) == nil)
        try await keychain.setSecret("first", for: item)
        #expect(try await keychain.secret(for: item) == "first")
        try await keychain.setSecret("zażółć", for: item)
        #expect(try await keychain.secret(for: item) == "zażółć")
      } catch {
        try? await keychain.removeSecret(for: item)
        throw error
      }
      try await keychain.removeSecret(for: item)
      try await keychain.removeSecret(for: item)
      #expect(try await keychain.secret(for: item) == nil)
    }
  }
#endif
