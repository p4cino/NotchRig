#if os(macOS)
  import Foundation
  import Security

  /// The user's login Keychain. Items never sync to iCloud.
  public struct SystemKeychain: KeychainStore {
    public init() {}

    public func secret(for item: KeychainItem) async throws -> String? {
      var query = attributes(of: item)
      query[kSecReturnData] = true
      query[kSecMatchLimit] = kSecMatchLimitOne

      var result: CFTypeRef?
      let status = SecItemCopyMatching(query as CFDictionary, &result)
      if status == errSecItemNotFound { return nil }
      try check(status)
      guard let data = result as? Data, let secret = String(data: data, encoding: .utf8) else {
        throw KeychainError.unreadableItem
      }
      return secret
    }

    public func setSecret(_ secret: String, for item: KeychainItem) async throws {
      let value: [CFString: Any] = [
        kSecValueData: Data(secret.utf8),
        kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
      ]
      let status = SecItemUpdate(attributes(of: item) as CFDictionary, value as CFDictionary)
      guard status == errSecItemNotFound else {
        return try check(status)
      }
      var newItem = attributes(of: item).merging(value) { _, new in new }
      newItem[kSecAttrLabel] = "Notch Hub (\(item.service))"
      try check(SecItemAdd(newItem as CFDictionary, nil))
    }

    public func removeSecret(for item: KeychainItem) async throws {
      let status = SecItemDelete(attributes(of: item) as CFDictionary)
      if status != errSecItemNotFound {
        try check(status)
      }
    }

    private func attributes(of item: KeychainItem) -> [CFString: Any] {
      [
        kSecClass: kSecClassGenericPassword,
        kSecAttrService: item.service,
        kSecAttrAccount: item.account,
        kSecAttrSynchronizable: false,
      ]
    }

    private func check(_ status: OSStatus) throws {
      guard status == errSecSuccess else { throw KeychainError.system(status: status) }
    }
  }
#endif
