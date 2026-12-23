import Foundation
import Security

/// The one way Navinx builds a Keychain query or a key's attributes (M1; the M0 rules in
/// `docs/mac/plan.md`). On a Mac every `SecItem*` call and `SecKeyCreateRandomKey` must carry
/// `kSecUseDataProtectionKeychain`: without it a Mac app reaches the old login keychain, where it sees and
/// can delete other apps' items and where a certificate's label is ignored. There is no fall back to that
/// keychain: a failure there (-34018 without the app's provisioning profile) is a failure. On the iPhone,
/// which has only the one keychain, the attributes go as given.
public enum KeychainQuery {
    /// `attributes`, with the Mac's flag added.
    public static func attributes(_ attributes: [CFString: Any]) -> [CFString: Any] {
        #if os(macOS)
        var attributes = attributes
        attributes[kSecUseDataProtectionKeychain] = true
        return attributes
        #else
        return attributes
        #endif
    }

    /// `attributes` as the dictionary a `SecItem*` call or `SecKeyCreateRandomKey` takes.
    public static func make(_ attributes: [CFString: Any]) -> CFDictionary {
        self.attributes(attributes) as CFDictionary
    }
}
