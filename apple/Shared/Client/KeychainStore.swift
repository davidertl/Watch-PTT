import Foundation
import Security

/// Stores the device token in the Keychain (ARCHITECTURE 6):
/// `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`, never synchronized
/// and not part of backups restored to another device.
struct KeychainStore: Sendable {
    enum KeychainError: Error, Equatable {
        case unexpectedStatus(OSStatus)
    }

    let service: String

    init(service: String = AppConstants.keychainService) {
        self.service = service
    }

    private func baseQuery(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
        ]
    }

    func read(account: String) -> String? {
        var query = baseQuery(account: account)
        query[kSecReturnData as String] = kCFBooleanTrue
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func write(_ value: String, account: String) throws {
        let data = Data(value.utf8)
        let query = baseQuery(account: account)
        let update: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var add = query
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let addStatus = SecItemAdd(add as CFDictionary, nil)
            guard addStatus == errSecSuccess else { throw KeychainError.unexpectedStatus(addStatus) }
        } else if status != errSecSuccess {
            throw KeychainError.unexpectedStatus(status)
        }
    }

    func delete(account: String) {
        SecItemDelete(baseQuery(account: account) as CFDictionary)
    }
}

/// Server URL + device token of this device.
struct StoredCredentials: Equatable, Sendable {
    var serverURL: URL
    var token: String
}

/// Persists the credentials: token in the Keychain, server URL in the
/// user defaults (not secret).
struct CredentialStore: Sendable {
    private static let tokenAccount = "deviceToken"
    private static let serverKey = "serverURL"

    let keychain: KeychainStore

    init(keychain: KeychainStore = KeychainStore()) {
        self.keychain = keychain
    }

    /// The configured server (also without a token, e.g. during setup).
    var serverURLString: String {
        get { UserDefaults.standard.string(forKey: Self.serverKey) ?? AppConstants.defaultServerURL }
        nonmutating set { UserDefaults.standard.set(newValue, forKey: Self.serverKey) }
    }

    func load() -> StoredCredentials? {
        guard let token = keychain.read(account: Self.tokenAccount), !token.isEmpty,
              let url = URL(string: serverURLString) else { return nil }
        return StoredCredentials(serverURL: url, token: token)
    }

    func save(_ credentials: StoredCredentials) throws {
        try keychain.write(credentials.token, account: Self.tokenAccount)
        serverURLString = credentials.serverURL.absoluteString
    }

    func clearToken() {
        keychain.delete(account: Self.tokenAccount)
    }
}
