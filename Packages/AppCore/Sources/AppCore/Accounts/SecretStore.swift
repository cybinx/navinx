import DeviceIdentity
import Foundation
import Security

/// Where passwords live. The app uses the Keychain; tests use `InMemorySecretStore`.
public protocol SecretStore: AnyObject {
    func read(_ key: String) -> String?
    /// False when the value couldn't be saved.
    @discardableResult func write(_ value: String, for key: String) -> Bool
    func delete(_ key: String)
}

/// Generic-password items under one service, readable after the first unlock so background
/// playback (C4) can reconnect while the phone is locked.
public final class KeychainSecretStore: SecretStore {
    public let service: String

    public nonisolated static let defaultService = "com.cybinx.navinx.app.servers"

    public init(service: String = KeychainSecretStore.defaultService) {
        self.service = service
    }

    /// Every query goes through `KeychainQuery`: on a Mac, the data-protection keychain only (M0's rules).
    private func query(_ key: String) -> [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: key,
        ]
    }

    /// True before the phone's first unlock since it was switched on: a login is saved, and the
    /// Keychain won't hand it over yet. False on a phone locked again later, when every item still
    /// reads (`AfterFirstUnlock`), and false with nothing saved.
    public var isLockedUntilFirstUnlock: Bool {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne,
        ]
        var result: CFTypeRef?
        return SecItemCopyMatching(KeychainQuery.make(query), &result) == errSecInteractionNotAllowed
    }

    public func read(_ key: String) -> String? {
        var query = query(key)
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(KeychainQuery.make(query), &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult public func write(_ value: String, for key: String) -> Bool {
        let data = Data(value.utf8)
        let attributes: [CFString: Any] = [
            kSecValueData: data,
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        // The update's second dictionary holds only what changes; the flag belongs to the query.
        var status = SecItemUpdate(KeychainQuery.make(query(key)), attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(KeychainQuery.make(query(key).merging(attributes) { $1 }), nil)
        }
        return status == errSecSuccess
    }

    public func delete(_ key: String) {
        SecItemDelete(KeychainQuery.make(query(key)))
    }
}

public final class InMemorySecretStore: SecretStore {
    public private(set) var values: [String: String] = [:]

    public func read(_ key: String) -> String? { values[key] }
    @discardableResult public func write(_ value: String, for key: String) -> Bool {
        values[key] = value
        return true
    }
    public func delete(_ key: String) { values[key] = nil }
}
