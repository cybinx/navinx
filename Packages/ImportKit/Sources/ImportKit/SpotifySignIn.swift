import CryptoKit
import Foundation

/// Signing in to a person's own Spotify account with a Spotify app's Client ID (the server's key, or one
/// pasted on the phone): the authorization code with PKCE, so no secret is needed or kept. Read-only
/// scopes. The system's sign-in sheet shows `address` and comes back to `redirectURI`.
public struct SpotifySignIn: Sendable, Hashable {
    public static let redirectURI = "navinx-spotify://callback"
    public static let callbackScheme = "navinx-spotify"
    public static let scopes = "playlist-read-private playlist-read-collaborative user-library-read user-follow-read"
    static let authorizeURL = URL(string: "https://accounts.spotify.com/authorize")!
    static let tokenURL = URL(string: "https://accounts.spotify.com/api/token")!

    public let clientID: String
    /// The PKCE code verifier: 43 to 128 characters of `[A-Za-z0-9-._~]`.
    public let verifier: String
    /// Sent with the sign-in and checked on the way back.
    public let state: String

    public init(clientID: String, verifier: String = SpotifySignIn.randomText(bytes: 64), state: String = SpotifySignIn.randomText(bytes: 16)) {
        self.clientID = clientID
        self.verifier = verifier
        self.state = state
    }

    /// URL-safe base64 of random bytes, without padding (64 bytes make 86 characters).
    public static func randomText(bytes count: Int) -> String {
        var generator = SystemRandomNumberGenerator()
        return base64URL(Data((0..<count).map { _ in UInt8.random(in: .min ... .max, using: &generator) }))
    }

    /// The S256 challenge: URL-safe base64 of the verifier's SHA-256, without padding.
    public static func challenge(for verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    public var challenge: String { Self.challenge(for: verifier) }

    /// Spotify's consent page.
    public var address: URL {
        var components = URLComponents(url: Self.authorizeURL, resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "redirect_uri", value: Self.redirectURI),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "scope", value: Self.scopes),
            URLQueryItem(name: "state", value: state),
        ]
        return components.url!
    }

    public enum Callback: Sendable, Equatable {
        case code(String)
        /// The person pressed Cancel on Spotify's page.
        case cancelled
        /// Spotify wouldn't sign this account in with this key (not on the key's list).
        case accountRefused
        /// Spotify doesn't take the key.
        case keyRefused
        /// Not our sign-in (another state), or Spotify failed.
        case failed
    }

    /// What Spotify's redirect back says.
    public func callback(_ url: URL) -> Callback {
        guard url.scheme == Self.callbackScheme,
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return .failed }
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard value("state") == state else { return .failed }
        if let error = value("error") {
            switch error {
            case "access_denied": return .cancelled
            case "invalid_client", "unauthorized_client": return .keyRefused
            case "server_error", "temporarily_unavailable", "invalid_request", "invalid_scope", "unsupported_response_type":
                return .failed
            default: return .accountRefused
            }
        }
        guard let code = value("code"), !code.isEmpty else { return .failed }
        return .code(code)
    }

    /// The code exchanged for tokens (no secret: the verifier proves the sign-in).
    public func tokenRequest(code: String) -> URLRequest {
        Self.form([
            ("grant_type", "authorization_code"), ("code", code), ("redirect_uri", Self.redirectURI),
            ("client_id", clientID), ("code_verifier", verifier),
        ])
    }

    /// A new access token from a kept refresh token.
    public static func refreshRequest(refreshToken: String, clientID: String) -> URLRequest {
        form([("grant_type", "refresh_token"), ("refresh_token", refreshToken), ("client_id", clientID)])
    }

    static func form(_ fields: [(String, String)]) -> URLRequest {
        var request = URLRequest(url: tokenURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        request.httpBody = Data(fields.map { name, value in
            "\(name)=\(value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")"
        }.joined(separator: "&").utf8)
        return request
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

/// Why talking to Spotify stopped.
public enum SpotifyFailure: Error, Sendable, Equatable {
    /// The account isn't on the key's list (its owner adds it under User Management on Spotify's dashboard).
    case accountRefused
    /// Spotify doesn't take the Client ID (`invalid_client`: a wrong one, or the app was removed).
    case keyRefused
    /// The kept sign-in is no longer taken (`invalid_grant` on a refresh): sign in again.
    case signInLapsed
    /// Anything else: no network, Spotify failing or too busy for too long, an answer not understood.
    case failed
}

/// Spotify's token answer.
public struct SpotifyTokens: Sendable, Equatable {
    public var accessToken: String
    /// Sent at sign-in, and sometimes anew on a refresh (the new one replaces the old).
    public var refreshToken: String?
    public var lifetime: TimeInterval

    public init(accessToken: String, refreshToken: String?, lifetime: TimeInterval) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.lifetime = lifetime
    }

    /// The token endpoint's answer, or why it refused.
    public static func read(status: Int, body: Data, isRefresh: Bool) throws(SpotifyFailure) -> SpotifyTokens {
        let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        if status == 200 {
            guard let access = json?["access_token"] as? String, !access.isEmpty else { throw .failed }
            let refresh = (json?["refresh_token"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let lifetime = (json?["expires_in"] as? NSNumber)?.doubleValue ?? 3600
            return SpotifyTokens(accessToken: access, refreshToken: refresh, lifetime: lifetime)
        }
        guard (400..<500).contains(status), status != 429 else { throw .failed }
        let error = json?["error"] as? String
        let description = (json?["error_description"] as? String ?? "").lowercased()
        switch error {
        case "invalid_client", "unauthorized_client":
            throw .keyRefused
        case "invalid_grant" where isRefresh:
            throw .signInLapsed
        default:
            if description.contains("not registered") { throw .accountRefused }
            throw status == 403 ? .accountRefused : .failed
        }
    }
}

/// How the import reaches Spotify. `SpotifyNetwork` is the real one; tests feed made-up answers.
public protocol SpotifyTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

/// Spotify over an ephemeral session: nothing cached, no cookies, no redirect followed (a token is never
/// carried anywhere else).
public final class SpotifyNetwork: NSObject, SpotifyTransport, URLSessionTaskDelegate, Sendable {
    private let session: URLSession

    public override init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        session = URLSession(configuration: configuration)
        super.init()
    }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request, delegate: self)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }

    public func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        nil
    }
}

/// The person's Spotify sign-in while the import talks to Spotify: the access token in memory only, renewed
/// from the refresh token, which `keep` saves (or drops, with nil) wherever the app keeps it.
public actor SpotifyAccess {
    public nonisolated let clientID: String
    private var refreshToken: String?
    private var access: (token: String, until: Date)?
    private let transport: any SpotifyTransport
    private let keep: @Sendable (String?) -> Void
    private let now: @Sendable () -> Date

    public init(
        clientID: String, refreshToken: String?, transport: any SpotifyTransport,
        now: @escaping @Sendable () -> Date = Date.init, keep: @escaping @Sendable (String?) -> Void
    ) {
        self.clientID = clientID
        self.refreshToken = refreshToken
        self.transport = transport
        self.now = now
        self.keep = keep
    }

    public var hasSignIn: Bool { refreshToken != nil || access != nil }

    /// After the sign-in sheet: the code exchanged for tokens.
    public func signIn(_ signIn: SpotifySignIn, code: String) async throws {
        let tokens = try await exchange(signIn.tokenRequest(code: code), isRefresh: false)
        take(tokens)
    }

    /// An access token good for at least a minute more.
    public func token() async throws -> String {
        if let access, access.until.timeIntervalSince(now()) > 60 { return access.token }
        return try await renew()
    }

    /// A new access token from the refresh token (after a 401, or when the old one runs out).
    public func renew() async throws -> String {
        guard let refreshToken else { throw SpotifyFailure.signInLapsed }
        do {
            let tokens = try await exchange(SpotifySignIn.refreshRequest(refreshToken: refreshToken, clientID: clientID), isRefresh: true)
            take(tokens)
            return tokens.accessToken
        } catch let failure as SpotifyFailure where failure == .signInLapsed || failure == .keyRefused {
            forget()
            throw failure
        }
    }

    /// Disconnect: nothing kept.
    public func forget() {
        refreshToken = nil
        access = nil
        keep(nil)
    }

    private func take(_ tokens: SpotifyTokens) {
        access = (tokens.accessToken, now().addingTimeInterval(tokens.lifetime))
        if let fresh = tokens.refreshToken, fresh != refreshToken {
            refreshToken = fresh
            keep(fresh)
        }
    }

    private func exchange(_ request: URLRequest, isRefresh: Bool) async throws -> SpotifyTokens {
        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await transport.send(request)
        } catch {
            try Task.checkCancellation()
            throw SpotifyFailure.failed
        }
        return try SpotifyTokens.read(status: response.statusCode, body: data, isRefresh: isRefresh)
    }
}
