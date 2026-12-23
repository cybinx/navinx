import Foundation
import HubKit
import ImportKit
import SubsonicKit

/// Which Spotify key the import's page offers (D258, D259): the server's when it has one (then only that),
/// else a key pasted on this phone.
public enum SpotifyKeyState: Equatable {
    case checking
    /// The server's key, by its Client ID.
    case server(String)
    /// The server has none: the person may use a key of their own.
    case none
    /// The server didn't answer the question (no network, a timeout, its error): ask again.
    case unchecked
}

/// The import's Spotify pages, opened through the tab's stack.
public enum SpotifyImportRoute: Hashable {
    /// "Your Own Spotify Key", for a server with no key.
    case ownKey
    /// The sign-in (when not connected yet) and the reading, with this Client ID.
    case read(clientID: String, isServerKey: Bool)
}

/// What Navinx keeps of Spotify on this phone:
/// - **the sign-in** (Spotify's refresh token), per saved server, in the Keychain under the app's one
///   service (`KeychainTidy` removes every other), with the Client ID and the account it was made for: a
///   server whose key changed, or a profile pointed at another account, drops it. Removed by Disconnect
///   Spotify, Sign Out and the server's removal. The access token is never kept.
/// - **a Client ID pasted on the phone** (no secret: it is in every sign-in address), in the settings.
public final class SpotifyLinkStore {
    public static let ownClientIDKey = "spotify_own_client_id"

    public nonisolated static func keychainName(_ profileID: UUID) -> String { "spotify.\(profileID.uuidString)" }

    private struct Link: Codable {
        var clientID: String
        var account: String
        var refreshToken: String

        private enum CodingKeys: String, CodingKey {
            case clientID = "client"
            case account = "account"
            case refreshToken = "token"
        }
    }

    private let secrets: any SecretStore
    private let defaults: UserDefaults

    public init(secrets: any SecretStore = KeychainSecretStore(), defaults: UserDefaults = .standard) {
        self.secrets = secrets
        self.defaults = defaults
    }

    /// The kept sign-in for this server and key, or nil. One kept for another key or account is dropped.
    public func refreshToken(for profile: ServerProfile, clientID: String) -> String? {
        let name = Self.keychainName(profile.id)
        guard let text = secrets.read(name) else { return nil }
        guard let link = try? JSONDecoder().decode(Link.self, from: Data(text.utf8)),
              link.clientID == clientID.lowercased(), link.account == profile.accountKey.login else {
            secrets.delete(name)
            return nil
        }
        return link.refreshToken
    }

    public func isConnected(_ profile: ServerProfile, clientID: String) -> Bool {
        refreshToken(for: profile, clientID: clientID) != nil
    }

    /// Keeps a sign-in (nil drops it).
    public func keep(_ refreshToken: String?, for profile: ServerProfile, clientID: String) {
        guard let refreshToken else {
            remove(profile.id)
            return
        }
        let link = Link(clientID: clientID.lowercased(), account: profile.accountKey.login, refreshToken: refreshToken)
        // A failed write mustn't leave an older sign-in in its place.
        guard let data = try? JSONEncoder().encode(link),
              secrets.write(String(decoding: data, as: UTF8.self), for: Self.keychainName(profile.id)) else {
            remove(profile.id)
            return
        }
    }

    public func remove(_ profileID: UUID) {
        secrets.delete(Self.keychainName(profileID))
    }

    /// The Client ID pasted on this phone (`SpotifyKeyClient.isClientID`), lowercased.
    public var ownClientID: String? {
        get {
            defaults.string(forKey: Self.ownClientIDKey).flatMap { SpotifyKeyClient.isClientID($0) ? $0.lowercased() : nil }
        }
        set {
            if let newValue, SpotifyKeyClient.isClientID(newValue) {
                defaults.set(newValue.lowercased(), forKey: Self.ownClientIDKey)
            } else {
                defaults.removeObject(forKey: Self.ownClientIDKey)
            }
        }
    }
}

/// Asks the server for its Spotify key (`GET /eq/import`), as the signed-in account at its address in use,
/// sharing the levels' and the server tab's session. Asked when the import's page opens; nothing is kept.
public enum SpotifyKeyCheck {
    public static func ask(client: SubsonicClient?, profile: UUID?, sessions: HubSessions = .shared) async -> SpotifyKeyState {
        #if DEBUG
        if let standIn = standIn { return standIn }
        #endif
        guard let client else { return .unchecked }
        // No signed login for this address: nothing is sent.
        guard let login = client.signedLoginQuery(for: SpotifyKeyClient.url(base: client.baseURL)) else { return .none }
        let account = HubAccount(
            baseURL: client.baseURL, username: client.config.username, login: login,
            loginDigest: HubIdentity(client).account, keys: AppKey.provider(for: profile)
        )
        switch await SpotifyKeyClient(account: account, sessions: sessions).ask() {
        case .key(let clientID): return .server(clientID)
        case .none: return .none
        case .unchecked: return .unchecked
        }
    }

    #if DEBUG
    /// `-UITestSpotifyKey <server|connected|none|failed|refused|lapsed|account|reading>` (debug builds, for
    /// one look at the page's states without a server's key or a Spotify sign-in): `server` a key to sign in
    /// with, `connected` a key already signed in, `none` no key, `failed` no answer; the last four open the
    /// reading page at once in that state (the key refused, the sign-in lapsed, the account refused, reading).
    public static var standInName: String? { UserDefaults.standard.string(forKey: "UITestSpotifyKey") }

    public static var standIn: SpotifyKeyState? {
        switch standInName {
        case nil: nil
        case "none": SpotifyKeyState.none
        case "failed": .unchecked
        default: .server("00000000000000000000000000000000")
        }
    }

    /// The reading page's state the stand-in opens, if any.
    public static var standInFailure: SpotifyImportModel.Phase? {
        switch standInName {
        case "refused": .failed(.keyRefused)
        case "lapsed": .failed(.signInLapsed)
        case "account": .failed(.accountRefused)
        case "reading": .reading
        default: nil
        }
    }
    #endif
}
