import Foundation
import Security

final class KeychainService {
    static let shared = KeychainService()
    private let defaults: UserDefaults
    private let readItem: (CFDictionary, UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus
    private let addItem: (CFDictionary, UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus

    init(defaults: UserDefaults = .standard,
         readItem: @escaping (CFDictionary, UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus = SecItemCopyMatching,
         addItem: @escaping (CFDictionary, UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus = SecItemAdd) {
        self.defaults = defaults
        self.readItem = readItem
        self.addItem = addItem
    }

    private func unavailableStore(_ status: OSStatus) -> Bool {
        [errSecMissingEntitlement, errSecNotAvailable, errSecNoSuchKeychain, errSecUnimplemented].contains(status)
    }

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
            defaults.removeObject(forKey: "secure_\(account)")
            return
        }
    }

    func getKey(forAccount account: String) -> String? {
        try? loadKey(forAccount: account)
    }

    /// A nil result means no credential exists. Settings surfaces locked
    /// stores and migration errors separately and lets the user retry.
    func loadKey(forAccount account: String) throws -> String? {
        let legacyName = "secure_\(account)"
        var writableStores: [Bool] = []
        var unavailable: OSStatus?
        for protected in [true, false] {
            var request = query(account, protected: protected)
            request[kSecReturnData as String] = true
            request[kSecMatchLimit as String] = kSecMatchLimitOne
            var result: CFTypeRef?
            let status = readItem(request as CFDictionary, &result)
            if status == errSecItemNotFound {
                writableStores.append(protected)
                continue
            }
            if unavailableStore(status) {
                if !protected || status != errSecMissingEntitlement { unavailable = status }
                continue
            }
            try check(status)
            guard let data = result as? Data, let key = String(data: data, encoding: .utf8) else {
                throw NSError(domain: NSOSStatusErrorDomain, code: Int(errSecDecode))
            }
            defaults.removeObject(forKey: legacyName)
            return key
        }

        guard let encoded = defaults.string(forKey: legacyName) else {
            if let unavailable { try check(unavailable) }
            return nil
        }
        guard let data = Data(base64Encoded: encoded), !data.isEmpty,
              let key = String(data: data, encoding: .utf8) else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(errSecDecode))
        }
        // Add only. A concurrent save may have created a newer item after
        // the lookup. Leave it intact and retry the lookup on the next call.
        for protected in writableStores {
            var item = query(account, protected: protected)
            item[kSecValueData as String] = data
            if protected { item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock }
            let status = addItem(item as CFDictionary, nil)
            if unavailableStore(status) { unavailable = status; continue }
            try check(status)
            defaults.removeObject(forKey: legacyName)
            return key
        }
        throw NSError(domain: NSOSStatusErrorDomain, code: Int(unavailable ?? errSecNotAvailable))
    }

    func deleteKey(forAccount account: String) throws {
        for protected in [true, false] {
            let status = SecItemDelete(query(account, protected: protected) as CFDictionary)
            if status == errSecItemNotFound || (protected && status == errSecMissingEntitlement) { continue }
            try check(status)
        }
        defaults.removeObject(forKey: "secure_\(account)")
    }
}
