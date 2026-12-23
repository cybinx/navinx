import Foundation
import Security
import Testing
@testable import DeviceIdentity

/// The Keychain query's shape only; nothing here calls the Keychain (M0's rule 5).
struct KeychainQueryTests {
    /// On a Mac every query carries the data-protection flag (the login keychain is never reached); on
    /// the iPhone the query is as given.
    @Test func theMacAsksForTheDataProtectionKeychain() {
        let query = KeychainQuery.attributes([kSecClass: kSecClassKey, kSecAttrApplicationTag: Data("t".utf8)])
        #expect(query[kSecClass] as? String == kSecClassKey as String)
        #if os(macOS)
        #expect(query[kSecUseDataProtectionKeychain] as? Bool == true)
        #expect(query.count == 3)
        #else
        #expect(query[kSecUseDataProtectionKeychain] == nil)
        #expect(query.count == 2)
        #endif
        let made = KeychainQuery.make([kSecClass: kSecClassCertificate]) as NSDictionary
        #expect(made.count == query.count - 1)
    }
}
