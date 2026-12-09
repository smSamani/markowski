import Foundation
import Security

/// API keys live in the Keychain and nowhere else.
///
/// Earlier builds fell back to writing the key, base64-encoded, into
/// `UserDefaults` whenever `SecItemAdd` failed — which is a plaintext plist in
/// `~/Library/Preferences`, readable by any process running as the user and
/// copied into backups. For an ad-hoc-signed build that failure was the normal
/// case: the data-protection keychain needs a keychain-access-groups
/// entitlement such a build doesn't have. Now the login keychain is tried
/// next, a failure is reported instead of hidden, and keys left in
/// `UserDefaults` by those builds are moved into the Keychain on first read.
final class KeychainService {
    static let shared = KeychainService()
    private init() {}

    private let serviceName = "com.markview.app.apikeys"

    /// `getKey` runs on every SwiftUI evaluation of the model picker (once per
    /// provider), and each Keychain query is an IPC round trip. Keys only
    /// change through this class, so a cache is safe.
    private var cache: [String: String?] = [:]
    private let lock = NSLock()

    private func cached(_ account: String) -> String?? {
        lock.lock(); defer { lock.unlock() }
        return cache[account]
    }

    private func setCache(_ value: String?, for account: String) {
        lock.lock(); defer { lock.unlock() }
        cache[account] = .some(value)
    }

    enum KeychainError: LocalizedError {
        case duplicateEntry
        case unknown(OSStatus)
        case itemNotFound
        case invalidData

        var errorDescription: String? {
            switch self {
            case .duplicateEntry: return "The key already exists in the Keychain."
            case .itemNotFound: return "No key was found in the Keychain."
            case .invalidData: return "The key couldn't be encoded."
            case .unknown(let status):
                let reason = SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)"
                return "The Keychain refused to store the key (\(reason))."
            }
        }
    }

    /// The data-protection keychain first (signed builds), then the classic
    /// login keychain, which every build can use.
    private let keychains = [true, false]

    func saveKey(_ key: String, forAccount account: String) throws {
        guard let data = key.data(using: .utf8) else {
            throw KeychainError.invalidData
        }

        var lastStatus = errSecSuccess
        for useDataProtection in keychains {
            let status = upsert(data, account: account, dataProtection: useDataProtection)
            if status == errSecSuccess {
                UserDefaults.standard.removeObject(forKey: legacyDefaultsKey(account))
                setCache(key, for: account)
                return
            }
            lastStatus = status
        }
        throw KeychainError.unknown(lastStatus)
    }

    func getKey(forAccount account: String) -> String? {
        if let hit = cached(account) { return hit }
        let key = readKey(forAccount: account)
        setCache(key, for: account)
        return key
    }

    private func readKey(forAccount account: String) -> String? {
        for useDataProtection in keychains {
            var query = baseQuery(account: account, dataProtection: useDataProtection)
            query[kSecReturnData as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne

            var result: AnyObject?
            if SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
               let data = result as? Data,
               let key = String(data: data, encoding: .utf8) {
                return key
            }
        }

        // A key an older build left in plaintext preferences: move it into the
        // Keychain (which also deletes the plaintext copy) and use it.
        if let base64 = UserDefaults.standard.string(forKey: legacyDefaultsKey(account)),
           let data = Data(base64Encoded: base64),
           let key = String(data: data, encoding: .utf8) {
            try? saveKey(key, forAccount: account)
            return key
        }

        return nil
    }

    func deleteKey(forAccount account: String) throws {
        for useDataProtection in keychains {
            _ = SecItemDelete(baseQuery(account: account, dataProtection: useDataProtection) as CFDictionary)
        }
        UserDefaults.standard.removeObject(forKey: legacyDefaultsKey(account))
        setCache(nil, for: account)
    }

    // MARK: - Internals

    private func baseQuery(account: String, dataProtection: Bool) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: account
        ]
        if dataProtection {
            query[kSecUseDataProtectionKeychain as String] = true
        }
        return query
    }

    /// Updates in place, adding only when there is nothing to update — the old
    /// delete-then-add lost the existing key whenever the add then failed.
    private func upsert(_ data: Data, account: String, dataProtection: Bool) -> OSStatus {
        let query = baseQuery(account: account, dataProtection: dataProtection)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        guard status == errSecItemNotFound else { return status }

        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(item as CFDictionary, nil)
    }

    private func legacyDefaultsKey(_ account: String) -> String { "secure_\(account)" }
}
