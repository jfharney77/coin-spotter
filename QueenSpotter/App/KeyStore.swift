import Foundation
import Security

/// Keeps API keys in the iOS Keychain, one entry per provider.
enum KeyStore {
  static let anthropicAccount = "anthropic-api-key"
  static let openRouterAccount = "openrouter-api-key"

  private static func query(_ account: String) -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: Bundle.main.bundleIdentifier ?? "queenspotter",
      kSecAttrAccount as String: account,
    ]
  }

  static func load(_ account: String = anthropicAccount) -> String {
    var lookup = query(account)
    lookup[kSecReturnData as String] = true
    lookup[kSecMatchLimit as String] = kSecMatchLimitOne
    var result: AnyObject?
    guard SecItemCopyMatching(lookup as CFDictionary, &result) == errSecSuccess,
      let data = result as? Data
    else { return "" }
    return String(decoding: data, as: UTF8.self)
  }

  static func save(_ key: String, account: String = anthropicAccount) {
    SecItemDelete(query(account) as CFDictionary)
    guard !key.isEmpty else { return }
    var item = query(account)
    item[kSecValueData as String] = Data(key.utf8)
    // Readable while locked, because detection runs with the phone in a pocket.
    item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
    SecItemAdd(item as CFDictionary, nil)
  }
}
