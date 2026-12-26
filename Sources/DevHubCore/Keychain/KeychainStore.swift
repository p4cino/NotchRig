import PluginKeychain

public typealias KeychainItem = PluginKeychain.KeychainItem
public typealias KeychainError = PluginKeychain.KeychainError
public typealias KeychainStore = PluginKeychain.KeychainStore

extension PluginKeychain.KeychainError: UserFacingError {}

#if os(macOS)
  public typealias SystemKeychain = PluginKeychain.SystemKeychain
#endif
