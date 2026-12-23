@testable import AppCore
import Foundation
import Security
import Testing
@testable import Navinx

/// The import's Spotify sign-in on the phone (D259): kept per server under the app's one Keychain service,
/// dropped for another key or account, removed with the server.
@MainActor @Suite(.serialized) struct SpotifyLinkTests {
    private let key = "0123456789abcdef0123456789abcdef"
    private let otherKey = "fedcba9876543210fedcba9876543210"

    private func profile(_ username: String = "api", id: UUID = UUID()) -> ServerProfile {
        ServerProfile(id: id, serverURL: "https://music.example", username: username, sendsPlainPassword: false)
    }

    private func defaults() -> UserDefaults {
        let name = "SpotifyLinkTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test func aSignInIsKeptForItsKeyAndAccountOnly() {
        let secrets = InMemorySecretStore()
        let store = SpotifyLinkStore(secrets: secrets, defaults: defaults())
        let server = profile()
        store.keep("r1", for: server, clientID: key.uppercased())
        #expect(store.refreshToken(for: server, clientID: key) == "r1")
        #expect(store.isConnected(server, clientID: key))
        // Its name says nothing but the import's word and the profile's id.
        #expect(secrets.values.keys.sorted() == ["spotify.\(server.id.uuidString)"])
        #expect(secrets.values.values.allSatisfy { !$0.contains("music.example") && !$0.contains("api\"") })

        // The profile pointed at another account: dropped.
        #expect(store.refreshToken(for: profile("someone", id: server.id), clientID: key) == nil)
        #expect(secrets.values.isEmpty)

        // The server's key changed: dropped.
        store.keep("r2", for: server, clientID: key)
        #expect(store.refreshToken(for: server, clientID: otherKey) == nil)
        #expect(store.refreshToken(for: server, clientID: key) == nil)

        // Disconnect.
        store.keep("r3", for: server, clientID: key)
        store.keep(nil, for: server, clientID: key)
        #expect(secrets.values.isEmpty)
    }

    @Test func removingTheServerRemovesItsSignInAndNoOther() {
        let secrets = InMemorySecretStore()
        let defaults = defaults()
        let profiles = ProfileStore(defaults: defaults, secrets: secrets)
        let one = profiles.save(profile(), password: "pw")
        let two = profiles.save(profile("test"), password: "pw2")
        let links = SpotifyLinkStore(secrets: secrets, defaults: defaults)
        links.keep("r1", for: one, clientID: key)
        links.keep("r2", for: two, clientID: key)

        profiles.delete(one)
        #expect(links.refreshToken(for: one, clientID: key) == nil)
        #expect(links.refreshToken(for: two, clientID: key) == "r2")

        // Sign Out's path.
        profiles.removeSpotifySignIn(two.id)
        #expect(links.refreshToken(for: two, clientID: key) == nil)
        #expect(profiles.password(for: two) == "pw2")
    }

    @Test func onlyAClientIDIsKeptAsTheOwnKey() {
        let store = SpotifyLinkStore(secrets: InMemorySecretStore(), defaults: defaults())
        store.ownClientID = "not a key"
        #expect(store.ownClientID == nil)
        store.ownClientID = key.uppercased()
        #expect(store.ownClientID == key)
        store.ownClientID = nil
        #expect(store.ownClientID == nil)
    }

    @Test func theKeychainTidyKeepsTheSignIn() {
        let service = KeychainSecretStore.defaultService
        let name = SpotifyLinkStore.keychainName(UUID())
        #expect(KeychainTidy.otherServices(in: [[kSecAttrService as String: service, kSecAttrAccount as String: name]], keeping: service).isEmpty)

        // In the simulator's Keychain: written as the app writes it, still there after the launch's tidy.
        let server = profile()
        let store = SpotifyLinkStore(secrets: KeychainSecretStore(), defaults: defaults())
        store.keep("r-tidy", for: server, clientID: key)
        let checked = defaults()
        checked.set(true, forKey: KeychainTidy.installCheckedKey)
        KeychainTidy.run(defaults: checked)
        #expect(store.refreshToken(for: server, clientID: key) == "r-tidy")
        store.remove(server.id)
        #expect(store.refreshToken(for: server, clientID: key) == nil)
    }

    @Test func theSignInWaitsForAWindowAFewSecondsAtMost() {
        #expect(SpotifySignInWait.next(inWindow: true) == .start)
        #expect(SpotifySignInWait.next(inWindow: false) == .wait(.seconds(3)))
    }
}
