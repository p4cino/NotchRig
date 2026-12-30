import DevHubCore
import PluginKeychain
import Testing

struct PluginKeychainTests {
  @Test func keychainItemSupportsEqualityAndHashing() {
    let a = KeychainItem(service: "dev.notchrig.test", account: "user")
    let b = KeychainItem(service: "dev.notchrig.test", account: "user")
    let c = KeychainItem(service: "dev.notchrig.other", account: "user")

    #expect(a == b)
    #expect(a != c)
    #expect(Set([a, b, c]).count == 2)
  }

  @Test func keychainErrorDescriptionsAndUserMessageMatch() {
    let unreadable = KeychainError.unreadableItem
    let system = KeychainError.system(status: -25300)

    #expect(unreadable.description == "The Keychain item could not be read.")
    #expect(unreadable.userMessage == unreadable.description)
    #expect(system.description == "The Keychain reported error -25300.")
    #expect(system.userMessage == system.description)
  }

  @Test func devHubCoreReexportsIdenticalPluginKeychainTypes() {
    #expect(PluginKeychain.KeychainItem.self == DevHubCore.KeychainItem.self)
    #expect(PluginKeychain.KeychainError.self == DevHubCore.KeychainError.self)
    #if os(macOS)
      #expect(PluginKeychain.SystemKeychain.self == DevHubCore.SystemKeychain.self)
    #endif
  }
}
