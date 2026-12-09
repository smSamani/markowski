import Foundation
import Security

final class KeychainService {
    static let shared = KeychainService()
    private init() {}

    private let serviceName = "com.markview.app.apikeys"

    private func query(_ account: String, protected: Bool) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: account,
            kSecUseDataProtectionKeychain as String: protected
        ]
    }

    private func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status), userInfo: [
                NSLocalizedDescriptionKey: SecCopyErrorMessageString(status, nil) as String? ?? "Keychain error (\(status))."
            ])
        }
    }

    func saveKey(_ key: String, forAccount account: String) throws {
        let value = [kSecValueData as String: Data(key.utf8)]
        // Update in place so a failed replacement leaves the old key intact.
        // An ad-hoc build may lack the entitlement for the data-protection
        // keychain. The macOS login keychain also secures generic passwords.
        for protected in [true, false] {
            let identity = query(account, protected: protected)
            var status = SecItemUpdate(identity as CFDictionary, value as CFDictionary)
            if protected && status == errSecItemNotFound {
                // A previous ad-hoc build may already own a login-keychain
                // item. Keep updating that record when signing changes.
                let existing = SecItemUpdate(query(account, protected: false) as CFDictionary, value as CFDictionary)
                if existing != errSecItemNotFound { status = existing }
            }
            if status == errSecItemNotFound {
                var item = identity.merging(value) { _, new in new }
                if protected { item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock }
                status = SecItemAdd(item as CFDictionary, nil)
            }
            if protected && status == errSecMissingEntitlement { continue }
            try check(status)
            UserDefaults.standard.removeObject(forKey: "secure_\(account)")
            return
        }
    }

    func getKey(forAccount account: String) -> String? {
        let legacyName = "secure_\(account)"
        for protected in [true, false] {
            var request = query(account, protected: protected)
            request[kSecReturnData as String] = true
            request[kSecMatchLimit as String] = kSecMatchLimitOne
            var result: CFTypeRef?
            let status = SecItemCopyMatching(request as CFDictionary, &result)
            if status == errSecItemNotFound || (protected && status == errSecMissingEntitlement) { continue }
            guard status == errSecSuccess, let data = result as? Data,
                  let key = String(data: data, encoding: .utf8) else { return nil }
            if UserDefaults.standard.object(forKey: legacyName) != nil {
                UserDefaults.standard.removeObject(forKey: legacyName)
            }
            return key
        }

        // Older builds stored base64 in preferences on a Keychain failure.
        // Keep that legacy entry recoverable until its migration succeeds.
        guard let encoded = UserDefaults.standard.string(forKey: legacyName),
              let data = Data(base64Encoded: encoded), let key = String(data: data, encoding: .utf8) else { return nil }
        do {
            try saveKey(key, forAccount: account)
            return key
        } catch {
            return nil
        }
    }

    func deleteKey(forAccount account: String) throws {
        for protected in [true, false] {
            let status = SecItemDelete(query(account, protected: protected) as CFDictionary)
            if status == errSecItemNotFound || (protected && status == errSecMissingEntitlement) { continue }
            try check(status)
        }
        UserDefaults.standard.removeObject(forKey: "secure_\(account)")
    }
}
