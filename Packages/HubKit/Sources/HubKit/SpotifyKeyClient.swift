import Foundation

/// The server's Spotify key for the import (`GET <account address>/eq/import`): the Client ID of a
/// Spotify app the server's admin set up, so every account on the server can sign in to its own Spotify
/// account with it. Asked as this account, like the levels (`MeterClient`): its session signs the request,
/// or its signed login goes in `X-Subsonic-Login`. No redirect is followed and nothing is kept: the import's
/// page asks each time it opens. A Client ID is no secret (it's in every Spotify sign-in address).
public struct SpotifyKeyClient: Sendable {
    public static let standardTimeout: TimeInterval = 10
    /// The answer is a few dozen bytes.
    public static let maxBytes = 64 * 1024

    public enum Answer: Sendable, Equatable {
        /// The server has a key: its Client ID (32 hex characters, lowercased).
        case key(clientID: String)
        /// No key here: the music server's own answer to a path it doesn't know (a 302, 404 or 405, any
        /// refusal), or a 200 this build can't read (another version, no key, a Client ID that isn't one).
        case none
        /// Couldn't tell: no answer, a timeout, a server error or a rate limit (5xx, 429).
        case unchecked
    }

    public let baseURL: URL
    private let auth: HubAuth
    private let timeout: TimeInterval

    /// The old way only: `login` on every call.
    public init(baseURL: URL, login: String, session: URLSession = HubClient.session, timeout: TimeInterval = standardTimeout) {
        self.baseURL = baseURL
        auth = .login(login, session)
        self.timeout = timeout
    }

    /// Signed with the account's session, signing in when needed.
    public init(account: HubAccount, sessions: HubSessions = .shared) {
        baseURL = account.baseURL
        auth = .account(account, sessions)
        timeout = Self.standardTimeout
    }

    /// Where the key is asked for, for an account's address.
    public static func url(base: URL) -> URL {
        base.appending(path: "eq").appending(component: "import")
    }

    public func ask() async -> Answer {
        var request = URLRequest(
            url: Self.url(base: baseURL), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout
        )
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await auth.load(request, maxBytes: Self.maxBytes) { response, _ in
                HubClient.isRefusal(response.statusCode)
            }
            return Self.answer(status: response.statusCode, body: data)
        } catch .invalid {
            // Longer than any key's answer.
            return .none
        } catch {
            return .unchecked
        }
    }

    static func answer(status: Int, body: Data) -> Answer {
        switch status {
        case 200:
            return clientID(in: body).map { .key(clientID: $0) } ?? .none
        case 429, 500...599:
            return .unchecked
        default:
            return .none
        }
    }

    /// `{"v": 1, "spotify": {"client_id": "<32 hex>"}}`; other fields are left alone.
    static func clientID(in body: Data) -> String? {
        guard let root = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              let version = root["v"] as? NSNumber, CFGetTypeID(version) != CFBooleanGetTypeID(),
              version.doubleValue == 1,
              let spotify = root["spotify"] as? [String: Any],
              let id = spotify["client_id"] as? String,
              isClientID(id) else { return nil }
        return id.lowercased()
    }

    /// A Spotify Client ID: 32 hex characters.
    public static func isClientID(_ text: String) -> Bool {
        text.utf8.count == 32 && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) || (65...70).contains($0) }
    }
}
