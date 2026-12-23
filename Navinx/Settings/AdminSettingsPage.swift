import AppCore
import HubKit
import SubsonicKit
import SwiftUI

/// Settings' Admin tab (D274), shown only to a Navidrome administrator (`adminRole`). Not in the Flutter app.
/// - **Waiting** (C112): when the server's add-on approves devices, its `waiting` screen (the phones that
///   applied, with their four words, Approve and Deny; the invites waiting), drawn as Settings' own
///   sections. Its words are the server's, so they stay out of the app (D106).
/// - **Users** (C112): every account, from Navidrome's own user list read as this administrator, with
///   New User (Navidrome's own API, no add-on needed) and, where the add-on approves devices, Invite
///   (the server's email-with-code invite, to the address the list gives).
/// - **People and their devices** (C115, D294): a person opens their approved devices, a device its whole
///   record with Rename, Revoke and Revoke and Change Password; Remove User; warning marks; the History.
///   From the add-on's `/panel/a` (`AdminDevicesModel`), where it approves devices.
/// - **The shared Spotify key** (C93): `SpotifyKeySection`.
struct AdminSettingsPage: View {
    /// The add-on's screen for the Admin tab, and the action that opens its invite sheet.
    static let waitingScreen = "waiting"

    @Environment(AccountModel.self) private var account
    @Environment(ToastCenter.self) private var toasts
    @State private var hub = HubModel()
    @State private var connector = HubConnector()
    /// Whether the server serves the waiting screen (an add-on that approves devices).
    @State private var approvesDevices = false
    /// The devices, for the people's rows and pages (C115).
    @State private var devices = AdminDevicesModel()
    @Environment(\.openLibraryRoute) private var openRoute

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            if approvesDevices, let waiting = hub.root {
                HubSectionsView(page: waiting)
                    .padding(.horizontal, 16)
                    .environment(\.hubInSettings, true)
                    .hubRefreshes(waiting)
            }
            AdminUsersSection(canInvite: approvesDevices, devices: devices) { await invite($0) }
            if devices.isOffered {
                SettingsSection(title: "HISTORY") {
                    SettingsRow(title: "Revoked Devices and Admin Log", action: { openRoute(.adminHistory(devices)) }) {
                        SettingsGlyph("clock.arrow.circlepath", colors: gradient(0x8E8E93, 0xAEAEB2))
                    } trailing: {
                        ImportChevron()
                    }
                    .accessibilityIdentifier("adminHistory")
                }
            }
            SpotifyKeySection()
        }
        .environment(hub)
        .sheet(item: $hub.sheet) { page in
            HubSheetView(page: page).environment(hub).hubSheetChrome(page)
        }
        .task(id: account.client.map(HubIdentity.init)) { await openWaiting() }
    }

    private func openWaiting() async {
        hub.connect = { [account, connector] in
            connector.connection(client: account.client, offline: account.isOffline, profile: account.active?.id)
        }
        hub.onToast = { [toasts] in toasts.show($0) }
        devices.makeClient = { [account] in AdminDevicesModel.client(for: account.client, profile: account.active?.id) }
        switch await hub.open(screen: Self.waitingScreen) {
        case .shown: approvesDevices = true
        case .absent: approvesDevices = false
        case .unreachable: break
        }
        await devices.reload()
    }

    /// The server's invite for `user`, to the address Navidrome holds for them: its sheet (the place, Send).
    private func invite(_ user: ServerUser) async {
        guard let email = user.email, let waiting = hub.root else { return }
        await hub.post(
            HubAction(id: "invite:" + user.username), from: waiting,
            control: AdminUsersSection.inviteControl(user), adding: ["inviteEmail": email]
        )
    }
}

/// The shared Spotify key for the import (C93, D258, D259): whether one is set (only its last four characters
/// shown), and a field to set or replace it through the server's own save action, which checks again that the
/// account is an administrator (`SpotifyKeySaver`).
struct SpotifyKeySection: View {
    enum KeyStatus: Equatable {
        case checking
        case set(clientID: String)
        case notSet
        case unchecked
    }

    /// The server's own words for a wrong ID (its key screen's).
    static let notAClientID = "That isn't a Client ID. It is 32 letters and numbers."
    static let refused = "Your server didn't take the key. It may not have a shared Spotify key."
    static let unreachable = "Couldn't reach your server. Try again."
    static let note = "Everyone signed in to this server uses this key to read their own Spotify library. "
        + "Add each person's Spotify email under the key's User Management on Spotify's dashboard (five at most)."

    @Environment(AccountModel.self) private var account
    @Environment(ToastCenter.self) private var toasts
    @State private var status: KeyStatus = .checking
    @State private var typed = ""
    @State private var problem: String?
    @State private var isSaving = false

    private var typedID: String? { SpotifyKeySaver.clientID(from: typed) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsSection(title: "SPOTIFY IMPORT") {
                SettingsRow(title: "Shared Spotify Key", subtitle: statusText) {
                    SettingsGlyph("key.fill", colors: gradient(0x1DB954, 0x1ED760))
                } trailing: {
                    switch status {
                    case .checking: ProgressView()
                    case .unchecked:
                        Button("Try Again") { Task { await check() } }
                            .accessibilityIdentifier("adminKeyRetry")
                    case .set, .notSet: EmptyView()
                    }
                }
                .accessibilityIdentifier("adminKeyStatus")
                SettingsRule(indent: 16)
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        TextField("Spotify Client ID", text: $typed)
                            .font(.system(size: 14, design: .monospaced))
                            .plainTextEntry()
                            .autocorrectionDisabled()
                            .submitLabel(.go)
                            .onSubmit { Task { await save() } }
                            .accessibilityIdentifier("adminKeyField")
                        PasteButton(payloadType: String.self) { strings in
                            guard let text = strings.first else { return }
                            Task { @MainActor in typed = text.trimmingCharacters(in: .whitespacesAndNewlines) }
                        }
                        .labelStyle(.titleOnly)
                        .buttonBorderShape(.capsule)
                        .accessibilityIdentifier("adminKeyPaste")
                    }
                    if let problem {
                        Text(problem)
                            .font(.system(size: 13))
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("adminKeyProblem")
                    }
                    Button {
                        Task { await save() }
                    } label: {
                        if isSaving {
                            ProgressView()
                        } else {
                            Text(isKeySet ? "Replace Key" : "Set Key")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(typed.isEmpty || isSaving || account.isOffline)
                    .accessibilityIdentifier("adminKeySave")
                }
                .padding(16)
            }
            Text(Self.note)
                .font(.system(size: 13))
                .foregroundStyle(Palette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 32)
        }
        .onChange(of: typed) { problem = nil }
        .task(id: account.active) { await check() }
    }

    private var isKeySet: Bool {
        if case .set = status { return true }
        return false
    }

    private var statusText: String {
        switch status {
        case .checking: "Checking…"
        case .set(let clientID): "Set · \(SpotifyKeySaver.masked(clientID))"
        case .notSet: "No key is set"
        case .unchecked: "Couldn't check the key"
        }
    }

    private func check() async {
        status = .checking
        guard !account.isOffline else { status = .unchecked; return }
        switch await SpotifyKeyCheck.ask(client: account.client, profile: account.active?.id) {
        case .server(let clientID): status = .set(clientID: clientID)
        case .none: status = .notSet
        default: status = .unchecked
        }
    }

    private func save() async {
        guard !isSaving else { return }
        guard typedID != nil else { problem = Self.notAClientID; return }
        guard let saver = SharedSpotifyKey.saver(client: account.client, profile: account.active?.id) else {
            problem = Self.refused
            return
        }
        isSaving = true
        defer { isSaving = false }
        switch await saver.save(typed) {
        case .saved(let clientID):
            status = .set(clientID: clientID)
            typed = ""
            problem = nil
            toasts.show("Saved.", checkmark: true)
        case .notAClientID: problem = Self.notAClientID
        case .refused: problem = Self.refused
        case .unreachable: problem = Self.unreachable
        }
    }
}

/// The saver for the signed-in account, at its address in use, sharing the server tab's session
/// (`HubModel.connection`); nil without a signed login for that address, so nothing is sent.
enum SharedSpotifyKey {
    static func saver(client: SubsonicClient?, profile: UUID?, sessions: HubSessions = .shared) -> SpotifyKeySaver? {
        guard let client, let login = client.signedLoginQuery(for: HubClient.rootURL(base: client.baseURL)) else { return nil }
        let account = HubAccount(
            baseURL: client.baseURL, username: client.config.username, login: login,
            loginDigest: HubIdentity(client).account, keys: AppKey.provider(for: profile)
        )
        return SpotifyKeySaver(
            actions: HubClient(account: account, sessions: sessions),
            keys: SpotifyKeyClient(account: account, sessions: sessions)
        )
    }
}
