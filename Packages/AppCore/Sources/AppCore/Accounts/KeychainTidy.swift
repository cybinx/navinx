import DeviceIdentity
import Foundation
import Security

/// Keeps the app's Keychain to the one service it uses: every generic password under any other
/// service (left by an earlier build) is removed. Nothing is named but the service that stays
/// (D116). Cheap and harmless when there's nothing else, so it runs on every launch.
///
/// **On a Mac only the one service's first-launch clear exists** (M0's rules 1–2): the loop over every other
/// service is compiled out there, so it can never reach another app's items, and every query carries the
/// data-protection keychain's flag (`KeychainQuery`).
public nonisolated enum KeychainTidy: Sendable {
    /// Set once an install's first launch has had its look at the Keychain.
    public static let installCheckedKey = "keychain_install_checked"

    public static func run(keeping service: String = KeychainSecretStore.defaultService, defaults: UserDefaults = .standard) {
        clearIfNewInstall(service: service, defaults: defaults)
        #if os(iOS)
        for other in otherServices(in: items(), keeping: service) {
            SecItemDelete(KeychainQuery.make([
                kSecClass: kSecClassGenericPassword,
                kSecAttrService: other,
            ]))
        }
        #endif
    }

    /// Keychain items outlive the app, but the profiles in `UserDefaults` don't: after a delete and
    /// reinstall every saved password would stay behind for good. So on an install's first launch,
    /// with no login saved, `service`'s items go. An update from a build without the flag has its
    /// logins saved, so it keeps them. While the Keychain is locked (before the first unlock) it
    /// waits for a later launch.
    public static func clearIfNewInstall(service: String, defaults: UserDefaults) {
        guard !defaults.bool(forKey: installCheckedKey) else { return }
        if !ProfileStore.hasLogins(in: defaults) {
            let status = SecItemDelete(KeychainQuery.make([
                kSecClass: kSecClassGenericPassword,
                kSecAttrService: service,
            ]))
            guard status == errSecSuccess || status == errSecItemNotFound else { return }
        }
        defaults.set(true, forKey: installCheckedKey)
    }

    /// The services in `items` (Keychain attributes) other than `service`; an item without one is left.
    public static func otherServices(in items: [[String: Any]], keeping service: String) -> Set<String> {
        Set(items.compactMap { item in
            guard let found = item[kSecAttrService as String] as? String, !found.isEmpty, found != service else {
                return nil
            }
            return found
        })
    }

    #if os(iOS)
    /// The attributes of every generic password the app can see (its own). The iPhone's only: on a Mac the
    /// same listing saw other apps' items (M0).
    private static func items() -> [[String: Any]] {
        var result: CFTypeRef?
        let status = SecItemCopyMatching(KeychainQuery.make([
            kSecClass: kSecClassGenericPassword,
            kSecMatchLimit: kSecMatchLimitAll,
            kSecReturnAttributes: true,
        ]), &result)
        guard status == errSecSuccess else { return [] }
        return result as? [[String: Any]] ?? []
    }
    #endif
}
