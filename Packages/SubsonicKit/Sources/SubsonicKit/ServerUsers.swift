import DeviceIdentity
import Foundation

/// One account on the server, as Navidrome's own user list (`GET /api/user`) gives it to an administrator.
public struct ServerUser: Sendable, Hashable, Identifiable, Decodable {
    public let id: String
    public let username: String
    public let name: String
    /// Nil when the account has none.
    public let email: String?
    public let isAdmin: Bool

    public init(id: String, username: String, name: String, email: String?, isAdmin: Bool) {
        self.id = id
        self.username = username
        self.name = name
        self.email = email
        self.isAdmin = isAdmin
    }

    enum CodingKeys: String, CodingKey {
        case id, name, email, isAdmin
        case username = "userName"
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        username = try values.decode(String.self, forKey: .username)
        name = (try? values.decodeIfPresent(String.self, forKey: .name)) ?? username
        let email = (try? values.decodeIfPresent(String.self, forKey: .email))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.email = (email?.isEmpty ?? true) ? nil : email
        isAdmin = (try? values.decodeIfPresent(Bool.self, forKey: .isAdmin)) ?? false
    }
}

/// What the New User form sends: the same fields as Navidrome's own web UI (the password typed by the
/// administrator, who passes it on to the person).
public struct NewServerUser: Sendable, Equatable {
    public var username: String
    public var name: String
    public var email: String
    public var password: String
    public var isAdmin: Bool

    public init(username: String = "", name: String = "", email: String = "", password: String = "", isAdmin: Bool = false) {
        self.username = username
        self.name = name
        self.email = email
        self.password = password
        self.isAdmin = isAdmin
    }

    /// The fields as sent: trimmed (never the password).
    var cleaned: NewServerUser {
        NewServerUser(
            username: username.trimmingCharacters(in: .whitespacesAndNewlines),
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            email: email.trimmingCharacters(in: .whitespacesAndNewlines),
            password: password, isAdmin: isAdmin
        )
    }

    /// Why the form can't be sent yet, in the words shown under it; nil when it can. Navidrome itself takes
    /// an empty username or password and any email, so the checks are its web UI's, made here.
    public var problem: String? {
        let user = cleaned
        if user.username.isEmpty { return "Enter a username." }
        if user.name.isEmpty { return "Enter a name." }
        if !user.email.isEmpty, !Self.looksLikeEmail(user.email) { return "That isn't an email address." }
        if user.password.isEmpty { return "Enter a password." }
        return nil
    }

    /// One @, a dot in the part after it, no spaces (the add-on's own test for an invite's address).
    public static func looksLikeEmail(_ text: String) -> Bool {
        let parts = text.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, text.count <= 254, !text.contains(where: \.isWhitespace) else {
            return false
        }
        let domain = parts[1].split(separator: ".", omittingEmptySubsequences: false)
        return domain.count >= 2 && domain.allSatisfy { !$0.isEmpty }
    }
}

/// Why a call to Navidrome's own API failed.
public enum ServerUsersError: Error, Sendable, Equatable {
    /// No answer, a timeout, a server error.
    case unreachable
    /// `/auth/login` refused the stored password.
    case signInRefused
    /// Signed in, but not as an administrator (or Navidrome said no to the call).
    case notAdmin
    /// The username is taken.
    case nameTaken
    /// Any other refusal.
    case refused

    /// What was being done, for a refusal's words.
    public enum Doing: Sendable {
        case create, changePassword, remove
    }

    /// The words shown for it, making a user.
    public var message: String { message(.create) }

    /// The words shown for it, for what was being done (C115: a password changed, a user removed).
    public func message(_ doing: Doing) -> String {
        switch self {
        case .unreachable: "Couldn't reach your server. Try again."
        case .signInRefused: "Your server didn't accept your password. Edit the server in Settings → Servers."
        case .notAdmin: "Your account isn't an admin on this server."
        case .nameTaken: "That username is taken."
        case .refused:
            switch doing {
            case .create: "Your server didn't make the user."
            case .changePassword: "Your server didn't change the password."
            case .remove: "Your server didn't remove the user."
            }
        }
    }
}

/// Sends a request and gives back its answer: the API's own sessions in the app, a stand-in in tests.
public protocol RequestSending: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

/// Over the API's session (`URLSessionTransport.apiSessions`): the device's certificate where the server
/// asks for it, TLS 1.3 and HTTP/3 first at a device-certificate server, as every other call.
public struct APISessionSender: RequestSending {
    public init() {}

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        var request = request
        DeviceCertificates.shared.prepare(&request)
        let (data, response) = try await DeviceCertificates.shared.data(for: request, on: URLSessionTransport.apiSessions.session)
        guard let http = response as? HTTPURLResponse else { throw SubsonicError.invalidResponse }
        return (data, http)
    }
}

/// The server's accounts through Navidrome's own API, as its web UI uses it (C112): `POST /auth/login`
/// with the signed-in administrator's own username and password for a token, then `GET /api/user` (the
/// list) or `POST /api/user` (a new account). Navidrome 0.64 gives a new account its default libraries
/// itself when none are named, as its web UI's form does. The token is used for that one call and kept
/// nowhere; nothing here is logged.
public struct ServerUsers: Sendable {
    public static let timeout: TimeInterval = 20
    private let baseURL: URL
    private let username: String
    private let password: String
    private let sender: any RequestSending

    public init(baseURL: URL, username: String, password: String, sender: any RequestSending = APISessionSender()) {
        self.baseURL = baseURL
        self.username = username
        self.password = password
        self.sender = sender
    }

    /// For the client's account at its address in use.
    public init(client: SubsonicClient, sender: any RequestSending = APISessionSender()) {
        self.init(baseURL: client.baseURL, username: client.config.username, password: client.config.password, sender: sender)
    }

    /// Every account, by username.
    public func list() async throws(ServerUsersError) -> [ServerUser] {
        let token = try await signIn()
        var components = URLComponents(url: baseURL.appending(path: "api/user"), resolvingAgainstBaseURL: false)
        components?.queryItems = [
            URLQueryItem(name: "_sort", value: "userName"), URLQueryItem(name: "_order", value: "ASC"),
            URLQueryItem(name: "_start", value: "0"), URLQueryItem(name: "_end", value: "1000"),
        ]
        guard let url = components?.url else { throw .refused }
        let (data, status) = try await call(request(url, method: "GET", token: token))
        guard status == 200 else { throw Self.failure(status: status, data: data) }
        guard let users = try? JSONDecoder().decode([ServerUser].self, from: data) else { throw .refused }
        return users.sorted { $0.username.localizedCaseInsensitiveCompare($1.username) == .orderedAscending }
    }

    /// Makes the account; its id. A form with a `problem` is never sent.
    @discardableResult
    public func create(_ new: NewServerUser) async throws(ServerUsersError) -> String {
        guard new.problem == nil else { throw .refused }
        let user = new.cleaned
        let token = try await signIn()
        var body: [String: Any] = [
            "userName": user.username, "name": user.name, "password": user.password, "isAdmin": user.isAdmin,
        ]
        if !user.email.isEmpty { body["email"] = user.email }
        var request = request(baseURL.appending(path: "api/user"), method: "POST", token: token)
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        let (data, status) = try await call(request)
        guard (200...299).contains(status) else { throw Self.failure(status: status, data: data) }
        struct Made: Decodable { let id: String }
        return (try? JSONDecoder().decode(Made.self, from: data))?.id ?? ""
    }

    /// Sets another account's password (C115), as Navidrome's web UI does: the account is read whole
    /// (`GET /api/user/<id>`) and sent back with the new `password` (`PUT /api/user/<id>`), so nothing else
    /// on it changes. Navidrome then refuses every sign-in with the old password, on all their devices.
    public func changePassword(userID: String, to password: String) async throws(ServerUsersError) {
        guard !userID.isEmpty, !password.isEmpty else { throw .refused }
        let token = try await signIn()
        let url = baseURL.appending(path: "api/user").appending(component: userID)
        let (data, status) = try await call(request(url, method: "GET", token: token))
        guard status == 200 else { throw Self.failure(status: status, data: data) }
        guard var record = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              (record["id"] as? String) == userID else { throw .refused }
        record["password"] = password
        record["currentPassword"] = nil
        var put = request(url, method: "PUT", token: token)
        put.httpBody = try? JSONSerialization.data(withJSONObject: record)
        let (answer, answered) = try await call(put)
        guard (200...299).contains(answered) else { throw Self.failure(status: answered, data: answer) }
    }

    /// Deletes another account (C115, `DELETE /api/user/<id>`). The app never offers it for the account
    /// signed in (Navidrome itself would allow it).
    public func remove(userID: String) async throws(ServerUsersError) {
        guard !userID.isEmpty else { throw .refused }
        let token = try await signIn()
        let url = baseURL.appending(path: "api/user").appending(component: userID)
        let (data, status) = try await call(request(url, method: "DELETE", token: token))
        guard (200...299).contains(status) else { throw Self.failure(status: status, data: data) }
    }

    /// Whether two usernames are the same account's (case and surrounding spaces ignored).
    public static func sameName(_ one: String, _ other: String) -> Bool {
        one.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(
            other.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame
    }

    // MARK: - The calls

    private func signIn() async throws(ServerUsersError) -> String {
        var request = request(baseURL.appending(path: "auth/login"), method: "POST", token: nil)
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["username": username, "password": password])
        let (data, status) = try await call(request)
        if status == 401 || status == 403 { throw .signInRefused }
        guard status == 200 else { throw Self.failure(status: status, data: data) }
        struct Answer: Decodable {
            let token: String?
            let isAdmin: Bool?
        }
        guard let answer = try? JSONDecoder().decode(Answer.self, from: data), let token = answer.token, !token.isEmpty else {
            throw .refused
        }
        guard answer.isAdmin == true else { throw .notAdmin }
        return token
    }

    private func request(_ url: URL, method: String, token: String?) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: Self.timeout)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if method == "POST" || method == "PUT" { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "X-ND-Authorization") }
        return request
    }

    private func call(_ request: URLRequest) async throws(ServerUsersError) -> (Data, Int) {
        do {
            let (data, response) = try await sender.send(request)
            return (data, response.statusCode)
        } catch {
            throw .unreachable
        }
    }

    /// A refusal's kind: a taken username is Navidrome's `{"errors": {"userName": "ra.validation.unique"}}`.
    static func failure(status: Int, data: Data) -> ServerUsersError {
        if status == 429 || (500...599).contains(status) { return .unreachable }
        if status == 401 || status == 403 { return .notAdmin }
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let errors = json["errors"] as? [String: Any], let field = errors["userName"] as? String,
           field.contains("unique") {
            return .nameTaken
        }
        return .refused
    }
}
