import Foundation
import Security

protocol SecretKeyStoreProtocol: Sendable {
    func saveApiKey(_ key: String, for account: String)
    func getApiKey(for account: String) -> String?
    func deleteApiKey(for account: String)
    func maskedKey(for account: String) -> String?
}

/// 基于 Apple Keychain 的安全密钥存储，绝不写入 UserDefaults 或日志
final class KeychainStore: SecretKeyStoreProtocol, Sendable {
    static let shared = KeychainStore()

    private let service: String

    init(service: String = "com.liteledger.ios.ai.keys") {
        self.service = service
    }

    func saveApiKey(_ key: String, for account: String) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            deleteApiKey(for: account)
            return
        }
        guard let data = trimmed.data(using: .utf8) else { return }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)

        var attributes = query
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(attributes as CFDictionary, nil)
    }

    func getApiKey(for account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func deleteApiKey(for account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }

    func maskedKey(for account: String) -> String? {
        guard let raw = getApiKey(for: account), !raw.isEmpty else { return nil }
        if raw.count <= 8 {
            return String(repeating: "•", count: raw.count)
        }
        let prefix = raw.prefix(4)
        let suffix = raw.suffix(4)
        return "\(prefix)••••••\(suffix)"
    }
}
