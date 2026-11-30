import Foundation

/// Sets the server's Spotify key for the import (D274), from Settings' Admin tab: the same action the
/// server's own key screen sends (`POST <account address>/panel`, `{"screen": "spotify", "action": "save",
/// "values": {"clientId": …}}`), then the key asked again at `GET /eq/import` to see that it took. The server
/// checks on every action that the account is one of its administrators; this sends nothing it hasn't
/// checked is a Client ID, and never logs or keeps the ID.
public struct SpotifyKeySaver: Sendable {
    public enum Outcome: Sendable, Equatable {
        /// The server now gives out this Client ID.
        case saved(clientID: String)
        /// Not 32 hex characters: nothing was sent.
        case notAClientID
        /// The server answered but didn't take it (a refusal, or the key it gives out is another one).
        case refused
        /// No answer, a timeout, a server error or a rate limit: try again.
        case unreachable
    }

    /// The server's screen and action for the key, and the value's name.
    static let screen = "spotify"
    static let action = "save"
    static let field = "clientId"

    private let actions: any HubAPI
    private let keys: SpotifyKeyClient

    public init(actions: any HubAPI, keys: SpotifyKeyClient) {
        self.actions = actions
        self.keys = keys
    }

    /// `raw` trimmed and lower-cased, when it is a Client ID.
    public static func clientID(from raw: String) -> String? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return SpotifyKeyClient.isClientID(value) ? value : nil
    }

    static func request(clientID: String) -> HubRequest {
        HubRequest(screen: screen, action: action, values: [field: clientID])
    }

    public func save(_ raw: String) async -> Outcome {
        guard let clientID = Self.clientID(from: raw) else { return .notAClientID }
        do {
            _ = try await actions.send(Self.request(clientID: clientID))
        } catch .refused(let status) where status == 429 || (500...599).contains(status) {
            return .unreachable
        } catch .unreachable {
            return .unreachable
        } catch {
            return .refused
        }
        switch await keys.ask() {
        case .key(let given) where given == clientID: return .saved(clientID: clientID)
        case .unchecked: return .unreachable
        default: return .refused
        }
    }

    /// A Client ID as Settings shows it: only its last four characters (`•••• abcd`).
    public static func masked(_ clientID: String) -> String {
        "•••• " + String(clientID.suffix(4))
    }
}
