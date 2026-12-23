import AppCore
import DeviceIdentity
import HubKit
import SubsonicKit
import SwiftUI

/// Settings › Server's lights for the server's add-ons (N83, D310; not in the Flutter app): one row each,
/// green where this server answers for it and grey where it isn't set up, checked each time the page opens
/// (never on a timer), then a link to the public page on setting them up. Every check is one the app
/// already makes, from what it holds or a read-only request: nothing here signs in, files a request or
/// keeps anything on the server. The names and lines are generic (D106).
@MainActor @Observable
final class ServerAddOnLights {
    enum Light: Equatable {
        case checking, on, off, unknown

        init(_ feature: ServerFeature) {
            switch feature {
            case .on: self = .on
            case .off: self = .off
            case .unknown: self = .unknown
            }
        }
    }

    private(set) var session: Light = .checking
    private(set) var devices: Light = .checking
    private(set) var knock: Light = .checking
    private(set) var levels: Light = .checking
    private(set) var spotifyKey: Light = .checking
    /// Bumped by every check: only the newest one's answers are shown.
    @ObservationIgnored private var round = 0

    /// Asks again for the signed-in account. Offline, or nothing signed in: every light is unknown.
    func check(client: SubsonicClient?, profile: ServerProfile?, offline: Bool) async {
        round += 1
        let mine = round
        guard let client, let profile, !offline else {
            (session, devices, knock, levels, spotifyKey) = (.unknown, .unknown, .unknown, .unknown, .unknown)
            return
        }
        (session, devices, knock, levels, spotifyKey) = (.checking, .checking, .checking, .checking, .checking)
        async let hub: Void = checkHub(client: client, profile: profile, round: mine)
        async let front: Void = checkFront(client: client, profile: profile, round: mine)
        _ = await (hub, front)
    }

    /// The session, the levels and the Spotify key: asked as the account at its address in use, over the
    /// session the server's tab and the levels share. While the hub holds neither a session nor the old way
    /// for it, nothing is sent (a request would sign in).
    private func checkHub(client: SubsonicClient, profile: ServerProfile, round: Int) async {
        guard let login = client.signedLoginQuery(for: MeterClient.url(base: client.baseURL, songID: "0")) else {
            // Legacy authentication: no token login, so none of these can be used.
            guard round == self.round else { return }
            (session, levels, spotifyKey) = (.off, .off, .off)
            return
        }
        let account = HubAccount(
            baseURL: client.baseURL, username: client.config.username, login: login,
            loginDigest: HubIdentity(client).account, keys: AppKey.provider(for: profile.id)
        )
        let standing = await HubSessions.shared.standing(for: account)
        guard round == self.round else { return }
        session = Light(standing)
        guard standing != .unknown else {
            (levels, spotifyKey) = (.unknown, .unknown)
            return
        }
        async let meter = MeterClient(account: account).light()
        async let key = SpotifyKeyCheck.ask(client: client, profile: profile.id)
        let (levelsAnswer, keyAnswer) = await (meter, key)
        guard round == self.round else { return }
        levels = Light(levelsAnswer)
        spotifyKey = Self.light(keyAnswer)
    }

    /// Device approval and the knock, at the account's main address only (https; C49).
    private func checkFront(client: SubsonicClient, profile: ServerProfile, round: Int) async {
        guard let origin = AccountModel.deviceOrigin(profile) else {
            // A plain-http main address is never asked about devices, and takes no knock.
            guard round == self.round else { return }
            (devices, knock) = (.off, .off)
            return
        }
        let devicesLight: Light
        if Self.holdsCertificate(profile.id, at: origin) {
            // Approved here: the server approves devices, and nothing needs asking.
            devicesLight = .on
        } else if let api = DeviceServices.live.api(client.config) {
            // `hello` only (the add-on writes nothing for a device it hasn't approved); it also says whether
            // the address takes knocks, as at sign-in.
            devicesLight = Self.light(await api.hello())
        } else {
            devicesLight = .off
        }
        guard round == self.round else { return }
        devices = devicesLight
        let knockLight: Light
        if KnockDescriptors.shared.descriptor(for: origin) != nil {
            knockLight = .on
        } else {
            // The DNS record a knock-only name has (N79): read, not kept.
            knockLight = await DNSKnockLookup().descriptor(for: origin.host) != nil ? .on : .off
        }
        guard round == self.round else { return }
        knock = knockLight
    }

    private static func holdsCertificate(_ profile: UUID, at origin: DeviceOrigin) -> Bool {
        DeviceRecords().record(for: profile).belongs(to: origin) && KeychainDeviceKeys().hasCertificate(for: profile)
    }

    /// Device approval from the server's `hello`: on when it approves devices (whether or not it requires it).
    static func light(_ hello: HelloResult) -> Light {
        switch hello {
        case .answer(let answer): answer.devices == .off ? .off : .on
        case .notOffered: .off
        case .unreachable: .unknown
        }
    }

    static func light(_ key: SpotifyKeyState) -> Light {
        switch key {
        case .server: .on
        case .none: .off
        case .unchecked, .checking: .unknown
        }
    }
}

/// The section: the lights, then the setup page's link.
struct ServerAddOnsSection: View {
    @Environment(AccountModel.self) private var account
    @Environment(HubModel.self) private var hub
    @Environment(\.openURL) private var openURL

    @State private var lights = ServerAddOnLights()

    /// The server's tab, from the app's own probe (launch, sign-in, the foreground): nothing is asked here.
    private var tabLight: ServerAddOnLights.Light {
        if hub.isShown { return .on }
        return account.client == nil || account.isOffline ? .unknown : .off
    }

    var body: some View {
        SettingsSection(title: "SERVER ADD-ONS") {
            AddOnLightRow(name: "Server Tab", line: "A tab of screens from your server", light: tabLight)
                .accessibilityIdentifier("addOnTab")
            SettingsRule()
            AddOnLightRow(name: "Device Approval", line: "Only devices the server approved can connect", light: lights.devices)
                .accessibilityIdentifier("addOnDevices")
            SettingsRule()
            AddOnLightRow(name: "Knock and HTTP/3", line: "The server stays silent until this \(DeviceFacts.shortName) knocks", light: lights.knock)
                .accessibilityIdentifier("addOnKnock")
            SettingsRule()
            AddOnLightRow(name: "Song Levels", line: "Equalizer bars that follow the song", light: lights.levels)
                .accessibilityIdentifier("addOnLevels")
            SettingsRule()
            AddOnLightRow(name: "Spotify Key", line: "Import from Spotify without a key of your own", light: lights.spotifyKey)
                .accessibilityIdentifier("addOnSpotifyKey")
            SettingsRule()
            AddOnLightRow(name: "Session Sign-In", line: "Your login crosses the network once", light: lights.session)
                .accessibilityIdentifier("addOnSession")
            SettingsRule()
            SettingsRow(
                title: "Set Up Add-ons",
                subtitle: "What each one does, and from which version",
                action: { openURL(PublicPages.addOnSetup) }
            ) {
                SettingsGlyph("book.pages", colors: gradient(0x007AFF, 0x5AC8FA))
            } trailing: {
                Image(systemName: "arrow.up.forward").font(.system(size: 17))
            }
            .accessibilityIdentifier("addOnSetup")
        }
        .task(id: account.active?.id) {
            await lights.check(client: account.client, profile: account.active, offline: account.isOffline)
        }
    }
}

/// One light: a green or grey dot, the add-on's name and its line, and the state in words.
private struct AddOnLightRow: View {
    let name: String
    let line: String
    let light: ServerAddOnLights.Light

    private var word: String {
        switch light {
        case .checking: "Checking"
        case .on: "On"
        case .off: "Not set up"
        case .unknown: "Unknown"
        }
    }

    var body: some View {
        HStack(spacing: 16) {
            Circle()
                .fill(light == .on ? Palette.green : Palette.secondaryText.opacity(0.45))
                .frame(width: 12, height: 12)
                .frame(width: 32)
            SettingsLabels(title: name, subtitle: line)
                .layoutPriority(1)
            if light == .checking {
                ProgressView().controlSize(.small)
            } else {
                Text(word)
                    .font(.system(size: 14))
                    .foregroundStyle(light == .on ? Palette.green : Palette.secondaryText)
                    .fixedSize()
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(minHeight: 48)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityValue(word)
        .accessibilityHint(line)
    }
}
