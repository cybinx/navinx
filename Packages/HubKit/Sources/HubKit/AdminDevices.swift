import DeviceIdentity
import Foundation

/// The server's approved, waiting and past devices, its open invites and its administrators' log, for
/// Settings' Admin tab (C115, D294): `GET <account address>/panel/a/devices`, which the server's add-on
/// answers only to a Navidrome administrator signed in with a session (anyone else gets the music server's
/// own answer to an unknown path, as a server without device approval does).
public struct AdminDevices: Sendable, Equatable, Decodable {
    /// The server's clock when it answered.
    public let now: Date
    /// Newest decision first: approved and waiting, and revoked, denied or expired ones the server still
    /// keeps (90 days).
    public let devices: [AdminDevice]
    public let invites: [AdminInvite]
    /// The administrators' actions, newest first (the server sends at most 100).
    public let log: [AdminLogEntry]

    public init(now: Date, devices: [AdminDevice], invites: [AdminInvite] = [], log: [AdminLogEntry] = []) {
        self.now = now
        self.devices = devices
        self.invites = invites
        self.log = log
    }

    private enum CodingKeys: String, CodingKey { case v, now, devices, invites, log }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        guard try values.decode(Int.self, forKey: .v) == 1 else {
            throw DecodingError.dataCorruptedError(forKey: .v, in: values, debugDescription: "Another version")
        }
        now = Date(timeIntervalSince1970: try values.decode(Double.self, forKey: .now))
        // One record this build can't read is left out, not the whole answer.
        devices = (try values.decodeIfPresent([Lenient<AdminDevice>].self, forKey: .devices) ?? []).compactMap(\.value)
        invites = (try values.decodeIfPresent([Lenient<AdminInvite>].self, forKey: .invites) ?? []).compactMap(\.value)
        log = (try values.decodeIfPresent([Lenient<AdminLogEntry>].self, forKey: .log) ?? []).compactMap(\.value)
    }

    /// The approved devices of `username` (as Navidrome spells it; the add-on keeps usernames lowercased),
    /// newest approval first.
    public func approved(of username: String) -> [AdminDevice] {
        let user = username.lowercased()
        return devices.filter { $0.user == user && $0.state == .approved }
    }

    /// The revoked, denied and expired devices, newest decision first.
    public var past: [AdminDevice] {
        devices.filter { [.revoked, .denied, .expired].contains($0.state) }
    }

    /// Every warning on `username`'s approved devices, once each kind.
    public func warnings(of username: String) -> [AdminDeviceWarning] {
        var seen = Set<AdminDeviceWarning.Kind>()
        return approved(of: username).flatMap { $0.warnings(now: now) }.filter { seen.insert($0.kind).inserted }
    }
}

/// One device as the add-on recorded it (`devices.json`, never its key or its certificate's body).
public struct AdminDevice: Sendable, Equatable, Hashable, Decodable, Identifiable {
    public enum State: String, Sendable, Equatable, Hashable {
        case approved, pending, revoked, denied, expired, unknown
    }

    /// The certificate it uses now (the newest issued).
    public struct Certificate: Sendable, Equatable, Hashable, Decodable {
        public let serial: String
        /// The start of its SHA-256 (16 hex characters).
        public let fingerprint: String
        public let notAfter: Date
        /// From when the phone renews it.
        public let renewAt: Date

        public init(serial: String, fingerprint: String, notAfter: Date, renewAt: Date) {
            self.serial = serial
            self.fingerprint = fingerprint
            self.notAfter = notAfter
            self.renewAt = renewAt
        }

        private enum CodingKeys: String, CodingKey { case serial, fingerprint, notAfter, renewAt }

        public init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            serial = try values.decode(String.self, forKey: .serial)
            fingerprint = try values.decode(String.self, forKey: .fingerprint)
            notAfter = Date(timeIntervalSince1970: try values.decode(Double.self, forKey: .notAfter))
            renewAt = Date(timeIntervalSince1970: try values.decode(Double.self, forKey: .renewAt))
        }

        /// `3f9a 21c0 7be4 d512`.
        public var shownFingerprint: String {
            stride(from: 0, to: fingerprint.count, by: 4).map { start in
                let from = fingerprint.index(fingerprint.startIndex, offsetBy: start)
                let to = fingerprint.index(from, offsetBy: min(4, fingerprint.count - start))
                return String(fingerprint[from..<to])
            }.joined(separator: " ")
        }
    }

    public let id: String
    /// Lowercased.
    public let user: String
    public let state: State
    /// The name the phone reported.
    public let name: String
    /// The administrator's own name for it, if one was given.
    public let label: String?
    public let model: String
    public let system: String
    public let app: String
    public let words: [String]
    public let attested: Bool
    /// When it asked.
    public let asked: Date?
    /// When it was approved, denied, revoked or expired.
    public let decided: Date?
    /// Wrong codes typed before it asked.
    public let wrong: Int
    /// "gateway" or "direct".
    public let via: String?
    /// How it met its invite's place: "home", "address" or "anywhere".
    public let place: String?
    public let address: String?
    public let seen: Date?
    /// Certificates issued for it; nil for a device approved before the add-on counted them.
    public let issued: Int?
    /// Certificates the add-on keeps for it (the last two): a floor for `issued` when that's nil.
    public let kept: Int
    public let certificate: Certificate?

    public init(
        id: String, user: String, state: State, name: String, label: String? = nil, model: String = "", system: String = "",
        app: String = "", words: [String] = [], attested: Bool = false, asked: Date? = nil, decided: Date? = nil,
        wrong: Int = 0, via: String? = nil, place: String? = nil, address: String? = nil, seen: Date? = nil,
        issued: Int? = nil, kept: Int = 0, certificate: Certificate? = nil
    ) {
        self.id = id
        self.user = user
        self.state = state
        self.name = name
        self.label = label
        self.model = model
        self.system = system
        self.app = app
        self.words = words
        self.attested = attested
        self.asked = asked
        self.decided = decided
        self.wrong = wrong
        self.via = via
        self.place = place
        self.address = address
        self.seen = seen
        self.issued = issued
        self.kept = kept
        self.certificate = certificate
    }

    private enum CodingKeys: String, CodingKey {
        case id, user, state, name, label, model, system, app, words, attested, asked, decided, wrong, via, address
        case seen, issued, kept, certificate
        case place = "where"
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func date(_ key: CodingKeys) -> Date? {
            (try? values.decodeIfPresent(Double.self, forKey: key)).flatMap { $0 }.map { Date(timeIntervalSince1970: $0) }
        }
        func text(_ key: CodingKeys) -> String? {
            let found = (try? values.decodeIfPresent(String.self, forKey: key)) ?? nil
            return (found?.isEmpty ?? true) ? nil : found
        }
        id = try values.decode(String.self, forKey: .id)
        user = try values.decode(String.self, forKey: .user)
        state = State(rawValue: (try? values.decode(String.self, forKey: .state)) ?? "") ?? .unknown
        name = text(.name) ?? ""
        label = text(.label)
        model = text(.model) ?? ""
        system = text(.system) ?? ""
        app = text(.app) ?? ""
        words = (try? values.decodeIfPresent([String].self, forKey: .words)) ?? []
        attested = (try? values.decodeIfPresent(Bool.self, forKey: .attested)) ?? false
        asked = date(.asked)
        decided = date(.decided)
        wrong = (try? values.decodeIfPresent(Int.self, forKey: .wrong)) ?? 0
        via = text(.via)
        place = text(.place)
        address = text(.address)
        seen = date(.seen)
        issued = (try? values.decodeIfPresent(Int.self, forKey: .issued)) ?? nil
        kept = (try? values.decodeIfPresent(Int.self, forKey: .kept)) ?? 0
        certificate = (try? values.decodeIfPresent(Certificate.self, forKey: .certificate)) ?? nil
    }

    /// The administrator's name for it, else the phone's.
    public var shownName: String { label ?? (name.isEmpty ? "Device" : name) }

    /// The warning marks (D294), for an approved device only: not seen for 30 days or more, its
    /// certificate ending within 3 days, not attested by Apple.
    public func warnings(now: Date) -> [AdminDeviceWarning] {
        guard state == .approved else { return [] }
        var found: [AdminDeviceWarning] = []
        if let last = seen ?? decided, now.timeIntervalSince(last) >= AdminDeviceWarning.unseenAfter {
            found.append(.notSeen(days: Int(now.timeIntervalSince(last) / 86_400)))
        }
        if let end = certificate?.notAfter, end.timeIntervalSince(now) < AdminDeviceWarning.endingWithin {
            found.append(.certificateEnds(days: max(0, Int((end.timeIntervalSince(now) / 86_400).rounded(.up)))))
        }
        if !attested { found.append(.notAttested) }
        return found
    }
}

/// A mark beside a person, a device and on a device's page (D294).
public enum AdminDeviceWarning: Sendable, Hashable {
    /// Not seen for this many whole days (30 or more).
    case notSeen(days: Int)
    /// Its certificate ends in this many days, rounded up (0: it has ended).
    case certificateEnds(days: Int)
    case notAttested

    public static let unseenAfter: TimeInterval = 30 * 86_400
    public static let endingWithin: TimeInterval = 3 * 86_400

    public enum Kind: Sendable, Hashable { case notSeen, certificateEnds, notAttested }

    public var kind: Kind {
        switch self {
        case .notSeen: .notSeen
        case .certificateEnds: .certificateEnds
        case .notAttested: .notAttested
        }
    }

    /// The words shown for it.
    public var text: String {
        switch self {
        case .notSeen(let days): "Not seen for \(days) days"
        case .certificateEnds(let days):
            days == 0 ? "Certificate has ended" : days == 1 ? "Certificate ends within a day" : "Certificate ends in \(days) days"
        case .notAttested: "Not attested by Apple"
        }
    }
}

/// An invite that hasn't been used yet.
public struct AdminInvite: Sendable, Equatable, Decodable {
    public let user: String
    public let place: String
    /// The address its code went to, masked.
    public let to: String?
    public let expires: Date

    private enum CodingKeys: String, CodingKey { case user, place, to, expires }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        user = try values.decode(String.self, forKey: .user)
        place = try values.decode(String.self, forKey: .place)
        to = (try? values.decodeIfPresent(String.self, forKey: .to)) ?? nil
        expires = Date(timeIntervalSince1970: try values.decode(Double.self, forKey: .expires))
    }
}

/// One line of the administrators' log: who did what to whom, when, and how it ended.
public struct AdminLogEntry: Sendable, Equatable, Hashable, Decodable {
    public let time: Date
    public let admin: String
    /// `invite`, `cancel-invite`, `approve`, `deny`, `revoke`, `rename`, `password-changed`,
    /// , `remove-user`, `account-deleted`, `key-save`, `key-remove`.
    public let action: String
    public let target: String?
    /// The address, masked.
    public let email: String?
    public let result: String

    public init(time: Date, admin: String, action: String, target: String? = nil, email: String? = nil, result: String) {
        self.time = time
        self.admin = admin
        self.action = action
        self.target = target
        self.email = email
        self.result = result
    }

    private enum CodingKeys: String, CodingKey { case t, admin, action, target, email, result }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        time = Date(timeIntervalSince1970: try values.decode(Double.self, forKey: .t))
        admin = (try? values.decode(String.self, forKey: .admin)) ?? ""
        action = try values.decode(String.self, forKey: .action)
        target = (try? values.decodeIfPresent(String.self, forKey: .target)) ?? nil
        email = (try? values.decodeIfPresent(String.self, forKey: .email)) ?? nil
        result = (try? values.decode(String.self, forKey: .result)) ?? ""
    }

    /// The action in words: "Approved", "Revoked", …
    public var actionText: String {
        switch action {
        case "invite": "Invited"
        case "cancel-invite": "Cancelled the invite of"
        case "approve": "Approved a device of"
        case "deny": "Denied a device of"
        case "revoke": "Revoked a device of"
        case "rename": "Renamed a device of"
        case "password-changed": "Changed the password of"
        case "remove-user": "Revoked every device of"
        case "account-deleted": "Removed the account of"
        case "key-save": "Saved the Spotify key"
        case "key-remove": "Removed the Spotify key"
        default: action
        }
    }
}

/// What the Admin tab asks the add-on to do (`POST <account address>/panel/a`).
public enum AdminDeviceAction: Sendable, Equatable, Encodable {
    public enum What: String, Sendable, Equatable { case password, delete }

    case revoke(id: String)
    /// An empty name gives the device its own name back.
    case rename(id: String, name: String)
    /// Every device of the user revoked, waiting ones denied and the open invite cancelled, before their
    /// account is deleted.
    case revokeUser(username: String)
    /// What Navidrome did with the password change or the deletion, for the server's log.
    case report(username: String, what: What, done: Bool)

    private enum CodingKeys: String, CodingKey { case action, id, name, user, why, what, result }

    public func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .revoke(let id):
            try values.encode("revoke", forKey: .action)
            try values.encode(id, forKey: .id)
        case .rename(let id, let name):
            try values.encode("rename", forKey: .action)
            try values.encode(id, forKey: .id)
            try values.encode(name, forKey: .name)
        case .revokeUser(let username):
            try values.encode("revoke-user", forKey: .action)
            try values.encode(username, forKey: .user)
            try values.encode("remove", forKey: .why)
        case .report(let username, let what, let done):
            try values.encode("report", forKey: .action)
            try values.encode(username, forKey: .user)
            try values.encode(what.rawValue, forKey: .what)
            try values.encode(done ? "done" : "failed", forKey: .result)
        }
    }
}

/// The add-on's answer to an action: whether it was done, and the words to show.
public struct AdminActionAnswer: Sendable, Equatable, Decodable {
    public let ok: Bool
    public let message: String

    public init(ok: Bool, message: String) {
        self.ok = ok
        self.message = message
    }
}

/// The Admin tab's device calls, signed with the account's session as the hub's are (`HubClient`).
public struct AdminDevicesClient: Sendable {
    public static let timeout: TimeInterval = 20
    public let baseURL: URL
    private let auth: HubAuth

    /// Signed with the account's session, signing in when needed.
    public init(account: HubAccount, sessions: HubSessions = .shared) {
        baseURL = account.baseURL
        auth = .account(account, sessions)
    }

    /// For tests: the account's signed login on every call.
    public init(baseURL: URL, login: String, session: URLSession = HubClient.session) {
        self.baseURL = baseURL
        auth = .login(login, session)
    }

    public static func dataURL(base: URL) -> URL {
        HubClient.rootURL(base: base).appending(path: "a").appending(component: "devices")
    }

    public static func actionURL(base: URL) -> URL {
        HubClient.rootURL(base: base).appending(path: "a")
    }

    /// Everything the Admin tab shows. `.refused`: no device approval here, or not an administrator now.
    public func load() async throws(HubError) -> AdminDevices {
        let data = try await call(request(Self.dataURL(base: baseURL)))
        do {
            return try JSONDecoder().decode(AdminDevices.self, from: data)
        } catch {
            throw .invalid
        }
    }

    public func act(_ action: AdminDeviceAction) async throws(HubError) -> AdminActionAnswer {
        var request = request(Self.actionURL(base: baseURL))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONEncoder().encode(action)
        let data = try await call(request)
        do {
            return try JSONDecoder().decode(AdminActionAnswer.self, from: data)
        } catch {
            throw .invalid
        }
    }

    private func request(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: Self.timeout)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        DeviceCertificates.shared.prepare(&request) // HTTP/3 first at a device-certificate server (C110)
        return request
    }

    private func call(_ request: URLRequest) async throws(HubError) -> Data {
        let (data, response) = try await auth.load(request) { response, _ in HubClient.isRefusal(response.statusCode) }
        guard response.statusCode == 200 else { throw .refused(status: response.statusCode) }
        return data
    }
}
