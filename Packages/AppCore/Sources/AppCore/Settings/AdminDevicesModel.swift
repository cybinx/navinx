import Foundation
import HubKit
import Observation
import SubsonicKit

/// The Admin tab's devices (C115, D294), from the server's add-on (`AdminDevicesClient`): each person's
/// approved devices, a device's whole record, rename, Revoke, Revoke and Change Password, Remove User and
/// the history. Navidrome's own account changes (the password, the deletion) are the app's, as the signed-in
/// administrator (`ServerUsers`, C112's way); the add-on holds no Navidrome login.
@Observable
public final class AdminDevicesModel: Hashable {
    public init() {}

    public enum Load: Equatable {
        case loading
        case shown
        /// No device approval on this server (or not an administrator now): nothing about devices is shown.
        case absent
        case failed
    }

    public private(set) var devices: AdminDevices?
    public private(set) var load: Load = .loading
    /// Bumped when a user is removed, so the Admin tab reads Navidrome's list again.
    public var usersRevision = 0
    @ObservationIgnored public var makeClient: () -> AdminDevicesClient? = { nil }

    /// Whether the server answers for devices (its add-on approves them).
    public var isOffered: Bool { devices != nil }

    public func reload() async {
        guard let client = makeClient() else {
            if devices == nil { load = .failed }
            return
        }
        if devices == nil { load = .loading }
        do {
            devices = try await client.load()
            load = .shown
        } catch .refused(let status) where status != 429 && !(500...599).contains(status) {
            devices = nil
            load = .absent
        } catch {
            if devices == nil { load = .failed }
        }
    }

    /// The add-on's answer, or nil when it couldn't be asked or didn't answer.
    public func act(_ action: AdminDeviceAction) async -> AdminActionAnswer? {
        guard let client = makeClient() else { return nil }
        return try? await client.act(action)
    }

    /// The client for the signed-in account at its address in use, sharing the hub's session; nil without a
    /// signed login for that address.
    public static func client(for client: SubsonicClient?, profile: UUID?, sessions: HubSessions = .shared) -> AdminDevicesClient? {
        guard let client, let login = client.signedLoginQuery(for: HubClient.rootURL(base: client.baseURL)) else { return nil }
        let account = HubAccount(
            baseURL: client.baseURL, username: client.config.username, login: login,
            loginDigest: HubIdentity(client).account, keys: AppKey.provider(for: profile)
        )
        return AdminDevicesClient(account: account, sessions: sessions)
    }

    public static func == (lhs: AdminDevicesModel, rhs: AdminDevicesModel) -> Bool { lhs === rhs }
    public func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
}

/// A person's page: what it opens with.
public struct AdminPersonRoute: Hashable {
    public let user: ServerUser
    public let model: AdminDevicesModel

    public init(user: ServerUser, model: AdminDevicesModel) {
        self.user = user
        self.model = model
    }
}

/// A device's page: the device, its person when known (the actions need their Navidrome account), the model.
public struct AdminDeviceRoute: Hashable {
    public let deviceID: String
    public let user: ServerUser?
    public let model: AdminDevicesModel

    public init(deviceID: String, user: ServerUser?, model: AdminDevicesModel) {
        self.deviceID = deviceID
        self.user = user
        self.model = model
    }
}
