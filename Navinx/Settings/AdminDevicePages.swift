import HubKit
import SubsonicKit
import SwiftUI

/// The Admin tab's devices (C115, D294), from the server's add-on (`AdminDevicesClient`): each person's
/// approved devices, a device's whole record, rename, Revoke, Revoke and Change Password, Remove User and
/// the history. Navidrome's own account changes (the password, the deletion) are the app's, as the signed-in
/// administrator (`ServerUsers`, C112's way); the add-on holds no Navidrome login.
@Observable
final class AdminDevicesModel: Hashable {
    enum Load: Equatable {
        case loading
        case shown
        /// No device approval on this server (or not an administrator now): nothing about devices is shown.
        case absent
        case failed
    }

    private(set) var devices: AdminDevices?
    private(set) var load: Load = .loading
    /// Bumped when a user is removed, so the Admin tab reads Navidrome's list again.
    var usersRevision = 0
    @ObservationIgnored var makeClient: () -> AdminDevicesClient? = { nil }

    /// Whether the server answers for devices (its add-on approves them).
    var isOffered: Bool { devices != nil }

    func reload() async {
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
    func act(_ action: AdminDeviceAction) async -> AdminActionAnswer? {
        guard let client = makeClient() else { return nil }
        return try? await client.act(action)
    }

    /// The client for the signed-in account at its address in use, sharing the hub's session; nil without a
    /// signed login for that address.
    static func client(for client: SubsonicClient?, profile: UUID?, sessions: HubSessions = .shared) -> AdminDevicesClient? {
        guard let client, let login = client.signedLoginQuery(for: HubClient.rootURL(base: client.baseURL)) else { return nil }
        let account = HubAccount(
            baseURL: client.baseURL, username: client.config.username, login: login,
            loginDigest: HubIdentity(client).account, keys: AppKey.provider(for: profile)
        )
        return AdminDevicesClient(account: account, sessions: sessions)
    }

    static func == (lhs: AdminDevicesModel, rhs: AdminDevicesModel) -> Bool { lhs === rhs }
    func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
}

/// A person's page: what it opens with.
struct AdminPersonRoute: Hashable {
    let user: ServerUser
    let model: AdminDevicesModel
}

/// A device's page: the device, its person when known (the actions need their Navidrome account), the model.
struct AdminDeviceRoute: Hashable {
    let deviceID: String
    let user: ServerUser?
    let model: AdminDevicesModel
}

// MARK: - Pieces

/// The orange mark for a row with warnings, read out as them.
struct AdminWarningMark: View {
    let warnings: [AdminDeviceWarning]

    var body: some View {
        if !warnings.isEmpty {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 15))
                .foregroundStyle(.orange)
                .accessibilityLabel(warnings.map(\.text).joined(separator: ", "))
        }
    }
}

/// A label and its value, as Settings' rows show them.
private struct AdminFact: View {
    let label: String
    let value: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label)
                .font(.system(size: 16))
            Spacer(minLength: 8)
            Text(value)
                .font(.system(size: 16))
                .foregroundStyle(Palette.secondaryText)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(minHeight: 44)
        .accessibilityElement(children: .combine)
    }
}

private extension Date {
    var shownDay: String { formatted(date: .abbreviated, time: .omitted) }
    var shownMoment: String { formatted(date: .abbreviated, time: .shortened) }
}

/// "seen 2 days ago", for a device's row.
private func seenText(_ device: AdminDevice, now: Date) -> String {
    guard let seen = device.seen else { return "never seen" }
    if now.timeIntervalSince(seen) < 3600 { return "seen within the hour" }
    return "seen " + seen.formatted(.relative(presentation: .named, unitsStyle: .wide))
}

/// A device's row, opening its page.
private struct AdminDeviceRow: View {
    let device: AdminDevice
    let now: Date
    let subtitle: String
    let open: () -> Void

    var body: some View {
        SettingsRow(title: device.shownName, subtitle: subtitle, action: open) {
            SettingsGlyph(device.model.lowercased().hasPrefix("ipad") ? "ipad" : "iphone", colors: gradient(0xFF9500, 0xFFB340))
        } trailing: {
            HStack(spacing: 10) {
                AdminWarningMark(warnings: device.warnings(now: now))
                ImportChevron()
            }
        }
        .accessibilityIdentifier("adminDevice-\(device.id)")
    }
}

// MARK: - A person

/// A person (C115): their account, their approved devices (each opening its page) and Remove User.
struct AdminPersonPage: View {
    let route: AdminPersonRoute

    @Environment(AccountModel.self) private var account
    @Environment(\.openLibraryRoute) private var openRoute
    @Environment(\.dismiss) private var dismiss
    @State private var isRemoving = false
    /// Set by the sheet once the user is gone: the page closes when the sheet has.
    @State private var wasRemoved = false

    private var user: ServerUser { route.user }
    private var model: AdminDevicesModel { route.model }
    private var isSelf: Bool { ServerUsers.sameName(user.username, account.client?.config.username ?? "") }

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                PageTitle(user.name)
                    .padding(.bottom, -16)
                SettingsSection(title: "ACCOUNT") {
                    AdminFact(label: "Username", value: user.username)
                    SettingsRule(indent: 16)
                    AdminFact(label: "Email", value: user.email ?? "None")
                    SettingsRule(indent: 16)
                    AdminFact(label: "Admin", value: user.isAdmin ? "Yes" : "No")
                }
                devicesSection
                if isSelf {
                    Text("This is your account.")
                        .font(.system(size: 13))
                        .foregroundStyle(Palette.secondaryText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 32)
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        SettingsSection(title: "REMOVE") {
                            SettingsRow(title: "Remove User…", titleColor: .red, action: account.isOffline ? nil : { isRemoving = true }) {
                                SettingsGlyph("person.badge.minus", colors: gradient(0xFF3B30, 0xFF6961))
                            }
                            .accessibilityIdentifier("adminRemoveUser")
                        }
                        Text("Deletes their account on your server, revokes all their devices and cancels any open invite.")
                            .font(.system(size: 13))
                            .foregroundStyle(Palette.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 32)
                    }
                }
            }
            .padding(.top, 16)
            .padding(.bottom, 40)
        }
        .refreshable { await model.reload() }
        .task { await model.reload() }
        .sheet(isPresented: $isRemoving, onDismiss: { if wasRemoved { dismiss() } }) {
            RemoveUserSheet(user: user, model: model) { wasRemoved = true }
        }
    }

    @ViewBuilder
    private var devicesSection: some View {
        switch model.load {
        case .absent:
            EmptyView()
        case .loading where model.devices == nil:
            ProgressView().frame(maxWidth: .infinity, minHeight: 48)
        case .failed where model.devices == nil:
            SettingsSection(title: "DEVICES") {
                SettingsRow(title: "Couldn't load the devices", subtitle: ServerUsersError.unreachable.message) {
                    SettingsGlyph("iphone", colors: gradient(0x8E8E93, 0xAEAEB2))
                } trailing: {
                    Button("Try Again") { Task { await model.reload() } }
                }
            }
        default:
            if let devices = model.devices {
                let approved = devices.approved(of: user.username)
                SettingsSection(title: "DEVICES") {
                    if approved.isEmpty {
                        SettingsRow(title: "No approved devices") {
                            SettingsGlyph("iphone.slash", colors: gradient(0x8E8E93, 0xAEAEB2))
                        }
                    }
                    ForEach(Array(approved.enumerated()), id: \.element.id) { index, device in
                        if index > 0 { SettingsRule() }
                        AdminDeviceRow(
                            device: device, now: devices.now,
                            subtitle: [device.model, seenText(device, now: devices.now)].filter { !$0.isEmpty }.joined(separator: " · ")
                        ) {
                            openRoute(.adminDevice(AdminDeviceRoute(deviceID: device.id, user: user, model: model)))
                        }
                    }
                }
            }
        }
    }
}

/// Remove User (C115): the username typed to confirm, then every device revoked and the invite cancelled
/// (the add-on), then the account deleted (Navidrome, as this administrator). It can't be undone.
private struct RemoveUserSheet: View {
    let user: ServerUser
    let model: AdminDevicesModel
    let removed: () -> Void

    @Environment(AccountModel.self) private var account
    @Environment(ToastCenter.self) private var toasts
    @Environment(\.dismiss) private var dismiss
    @State private var typed = ""
    @State private var problem: String?
    @State private var isSending = false

    private var matches: Bool { typed.trimmingCharacters(in: .whitespacesAndNewlines) == user.username }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("This deletes \(user.name)'s account on your server, revokes all their devices and cancels any open invite. It can't be undone.")
                    TextField("Type \(user.username) to confirm", text: $typed)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("removeUserConfirm")
                } footer: {
                    if let problem {
                        Text(problem).foregroundStyle(.red)
                    }
                }
                Section {
                    Button(role: .destructive) {
                        Task { await remove() }
                    } label: {
                        if isSending { ProgressView() } else { Text("Remove \(user.username)") }
                    }
                    .disabled(!matches || isSending)
                    .accessibilityIdentifier("removeUserButton")
                }
            }
            .navigationTitle("Remove User")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                }
            }
            .onChange(of: typed) { problem = nil }
        }
        .interactiveDismissDisabled(isSending)
    }

    private func remove() async {
        guard matches, !isSending else { return }
        guard let client = account.client, !account.isOffline else { problem = ServerUsersError.unreachable.message; return }
        guard !ServerUsers.sameName(user.username, client.config.username) else { problem = "That's your own account."; return }
        isSending = true
        defer { isSending = false }
        // The devices first: while the account is still there, a failure here can be tried again.
        if model.isOffered {
            guard let answer = await model.act(.revokeUser(username: user.username)) else {
                problem = ServerUsersError.unreachable.message
                return
            }
            guard answer.ok else { problem = answer.message; return }
        }
        do {
            try await ServerUsers(client: client).remove(userID: user.id)
        } catch {
            if model.isOffered { _ = await model.act(.report(username: user.username, what: .delete, done: false)) }
            problem = model.isOffered ? "Their devices were revoked, but the account wasn't removed: " + error.message(.remove)
                : error.message(.remove)
            return
        }
        if model.isOffered { _ = await model.act(.report(username: user.username, what: .delete, done: true)) }
        toasts.show("Removed \(user.name).", checkmark: true)
        model.usersRevision += 1
        removed()
        await model.reload()
        dismiss()
    }
}

// MARK: - A device

/// Everything recorded about a device (C115): who and what it is, its request, where it enrolled, when it was
/// last seen, its certificate; for an approved one, Rename, Revoke and Revoke and Change Password.
struct AdminDevicePage: View {
    let route: AdminDeviceRoute

    @Environment(AccountModel.self) private var account
    @Environment(ToastCenter.self) private var toasts
    @Environment(\.dismiss) private var dismiss
    @State private var newName = ""
    @State private var isRenaming = false
    /// Which removal waits for its second tap.
    @State private var confirming: Removal?
    @State private var password = ""
    @State private var problem: String?
    @State private var isSending = false

    enum Removal { case revoke, revokeAndPassword }

    private var model: AdminDevicesModel { route.model }
    private var device: AdminDevice? { model.devices?.devices.first { $0.id == route.deviceID } }
    private var now: Date { model.devices?.now ?? .now }
    private var isSelf: Bool { ServerUsers.sameName(route.user?.username ?? "", account.client?.config.username ?? "") }

    var body: some View {
        ScrollView {
            if let device {
                content(device)
                    .padding(.top, 16)
                    .padding(.bottom, 40)
            } else if model.load == .loading {
                ProgressView().frame(maxWidth: .infinity, minHeight: 120)
            } else {
                Text("That device isn't on the server any more.")
                    .foregroundStyle(Palette.secondaryText)
                    .frame(maxWidth: .infinity, minHeight: 120)
            }
        }
        .refreshable { await model.reload() }
        .onAppear { newName = device?.label ?? "" }
    }

    private func content(_ device: AdminDevice) -> some View {
        VStack(spacing: 24) {
            PageTitle(device.shownName)
                .padding(.bottom, -16)
            let warnings = device.warnings(now: now)
            if !warnings.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(warnings, id: \.self) { warning in
                        Label(warning.text, systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 15))
                            .foregroundStyle(.orange)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 32)
                .accessibilityIdentifier("adminDeviceWarnings")
            }
            SettingsSection(title: "DEVICE") {
                facts([
                    device.label != nil ? ("Its own name", device.name) : ("Name", device.name),
                    ("Model", device.model.isEmpty ? "Unknown" : device.model),
                    ("iOS", device.system.isEmpty ? "Unknown" : device.system),
                    ("Navinx", device.app.isEmpty ? "Unknown" : device.app),
                    ("Words", device.words.joined(separator: " ")),
                    ("Attested by Apple", device.attested ? "Yes" : "No"),
                    ("User", device.user),
                ])
            }
            SettingsSection(title: "REQUEST") {
                facts([
                    ("Asked", device.asked?.shownMoment ?? "Unknown"),
                    (decidedLabel(device.state), device.decided?.shownMoment ?? "—"),
                    ("Wrong codes first", "\(device.wrong)"),
                    ("Enrolled via", device.via == "gateway" ? "The gateway" : "Home"),
                    ("Address", device.address ?? "Unknown"),
                    ("Last seen", device.seen?.shownMoment ?? "Never"),
                ])
            }
            if let certificate = device.certificate {
                SettingsSection(title: "CERTIFICATE") {
                    facts([
                        ("Serial", certificate.serial),
                        ("SHA-256", certificate.shownFingerprint + " …"),
                        ("Ends", certificate.notAfter.shownMoment),
                        ("Renews from", certificate.renewAt.shownDay),
                        ("Issued", device.issued.map(String.init) ?? "\(max(device.kept, 1)) or more"),
                    ])
                }
            }
            if device.state == .approved {
                renameSection(device)
                removeSection(device)
            }
        }
    }

    private func decidedLabel(_ state: AdminDevice.State) -> String {
        switch state {
        case .approved: "Approved"
        case .denied: "Denied"
        case .revoked: "Revoked"
        case .expired: "Expired"
        case .pending, .unknown: "Decided"
        }
    }

    private func facts(_ rows: [(String, String)]) -> some View {
        ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
            if index > 0 { SettingsRule(indent: 16) }
            AdminFact(label: row.0, value: row.1)
        }
    }

    private func renameSection(_ device: AdminDevice) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            SettingsSection(title: "NAME") {
                HStack {
                    TextField(device.name, text: $newName)
                        .submitLabel(.done)
                        .onSubmit { Task { await rename(device) } }
                        .accessibilityIdentifier("adminDeviceName")
                    if isRenaming {
                        ProgressView()
                    } else {
                        Button("Save") { Task { await rename(device) } }
                            .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines) == (device.label ?? "") || account.isOffline)
                            .accessibilityIdentifier("adminDeviceRename")
                    }
                }
                .padding(16)
            }
            Text("Your own name for it. Empty, it shows the name the phone gave: \(device.name).")
                .font(.system(size: 13))
                .foregroundStyle(Palette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 32)
        }
    }

    private func removeSection(_ device: AdminDevice) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsSection(title: "REMOVE") {
                VStack(alignment: .leading, spacing: 12) {
                    Button {
                        Task { await revoke(device) }
                    } label: {
                        Text(confirming == .revoke ? "Confirm" : "Revoke").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .tint(confirming == .revoke ? .red : nil)
                    .disabled(isSending || account.isOffline)
                    .accessibilityIdentifier("adminRevoke")
                    if confirming == .revoke {
                        Text("Tap Confirm to revoke. It can't renew; change the password to cut it off at once.")
                            .font(.system(size: 13))
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !isSelf, route.user != nil {
                        Button {
                            Task { await revokeAndChangePassword(device) }
                        } label: {
                            Text(confirming == .revokeAndPassword ? "Confirm" : "Revoke and Change Password").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .tint(confirming == .revokeAndPassword ? .red : nil)
                        .disabled(isSending || account.isOffline || (confirming == .revokeAndPassword && password.isEmpty))
                        .accessibilityIdentifier("adminRevokeAndPassword")
                        if confirming == .revokeAndPassword {
                            SecureField("New password for \(device.user)", text: $password)
                                .textContentType(.newPassword)
                                .padding(10)
                                .background(Palette.background, in: .rect(cornerRadius: 8))
                                .accessibilityIdentifier("adminNewPassword")
                            Text("This signs out all of \(device.user)'s devices, not only this one: each must sign in again with the new password. Send it to them yourself. Tap Confirm to revoke this device and change the password.")
                                .font(.system(size: 13))
                                .foregroundStyle(.red)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if isSending { ProgressView().frame(maxWidth: .infinity) }
                    if let problem {
                        Text(problem)
                            .font(.system(size: 13))
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("adminDeviceProblem")
                    }
                }
                .padding(16)
            }
        }
    }

    // MARK: The actions

    private func rename(_ device: AdminDevice) async {
        guard !isRenaming else { return }
        isRenaming = true
        defer { isRenaming = false }
        guard let answer = await model.act(.rename(id: device.id, name: newName)) else {
            toasts.show(ServerUsersError.unreachable.message)
            return
        }
        toasts.show(answer.message, checkmark: answer.ok)
        await model.reload()
        newName = self.device?.label ?? ""
    }

    private func revoke(_ device: AdminDevice) async {
        problem = nil
        guard confirming == .revoke else { confirming = .revoke; return }
        confirming = nil
        isSending = true
        defer { isSending = false }
        guard let answer = await model.act(.revoke(id: device.id)) else {
            problem = ServerUsersError.unreachable.message
            return
        }
        guard answer.ok else { problem = answer.message; return }
        toasts.show(answer.message, checkmark: true)
        await model.reload()
        dismiss()
    }

    /// Revoke, then the user's password changed in Navidrome as this administrator (New User's way, C112).
    private func revokeAndChangePassword(_ device: AdminDevice) async {
        problem = nil
        guard confirming == .revokeAndPassword else {
            confirming = .revokeAndPassword
            password = ""
            return
        }
        guard !password.isEmpty, let user = route.user else { return }
        guard let client = account.client, !account.isOffline else { problem = ServerUsersError.unreachable.message; return }
        isSending = true
        defer { isSending = false }
        guard let answer = await model.act(.revoke(id: device.id)) else {
            problem = ServerUsersError.unreachable.message
            return
        }
        guard answer.ok else { problem = answer.message; return }
        do {
            try await ServerUsers(client: client).changePassword(userID: user.id, to: password)
        } catch {
            _ = await model.act(.report(username: user.username, what: .password, done: false))
            problem = "The device was revoked, but the password wasn't changed: " + error.message(.changePassword)
            confirming = nil
            password = ""
            await model.reload()
            return
        }
        _ = await model.act(.report(username: user.username, what: .password, done: true))
        confirming = nil
        password = ""
        toasts.show("Revoked, and \(user.username)'s password changed.", checkmark: true)
        await model.reload()
        dismiss()
    }
}

// MARK: - History

/// The revoked, denied and expired devices the server keeps (90 days), and the administrators' log, newest
/// first (C115).
struct AdminHistoryPage: View {
    let model: AdminDevicesModel

    @Environment(\.openLibraryRoute) private var openRoute

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                PageTitle("History")
                    .padding(.bottom, -16)
                if let devices = model.devices {
                    pastSection(devices)
                    logSection(devices)
                } else if model.load == .loading {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 120)
                } else {
                    Text(ServerUsersError.unreachable.message)
                        .foregroundStyle(Palette.secondaryText)
                        .frame(maxWidth: .infinity, minHeight: 120)
                }
            }
            .padding(.top, 16)
            .padding(.bottom, 40)
        }
        .refreshable { await model.reload() }
        .task { await model.reload() }
    }

    private func pastSection(_ devices: AdminDevices) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            SettingsSection(title: "REVOKED AND DENIED") {
                if devices.past.isEmpty {
                    SettingsRow(title: "None") {
                        SettingsGlyph("iphone.slash", colors: gradient(0x8E8E93, 0xAEAEB2))
                    }
                }
                ForEach(Array(devices.past.enumerated()), id: \.element.id) { index, device in
                    if index > 0 { SettingsRule() }
                    AdminDeviceRow(device: device, now: devices.now, subtitle: pastSubtitle(device)) {
                        openRoute(.adminDevice(AdminDeviceRoute(deviceID: device.id, user: nil, model: model)))
                    }
                }
            }
            Text("Kept for 90 days.")
                .font(.system(size: 13))
                .foregroundStyle(Palette.secondaryText)
                .padding(.horizontal, 32)
        }
    }

    private func pastSubtitle(_ device: AdminDevice) -> String {
        let state = switch device.state {
        case .revoked: "Revoked"
        case .denied: "Denied"
        case .expired: "Expired"
        default: "Decided"
        }
        return [device.user, [state, device.decided?.shownDay].compactMap(\.self).joined(separator: " ")].joined(separator: " · ")
    }

    private func logSection(_ devices: AdminDevices) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            SettingsSection(title: "ADMIN LOG") {
                if devices.log.isEmpty {
                    SettingsRow(title: "Nothing yet") {
                        SettingsGlyph("list.bullet.rectangle", colors: gradient(0x8E8E93, 0xAEAEB2))
                    }
                }
                ForEach(Array(devices.log.enumerated()), id: \.offset) { index, entry in
                    if index > 0 { SettingsRule() }
                    SettingsRow(title: logTitle(entry), subtitle: logSubtitle(entry)) {
                        SettingsGlyph("person.badge.key.fill", colors: gradient(0x5E5CE6, 0x7D7AFF))
                    }
                }
            }
            Text("The newest \(devices.log.count == 100 ? "100 " : "")actions, by the admin who made them.")
                .font(.system(size: 13))
                .foregroundStyle(Palette.secondaryText)
                .padding(.horizontal, 32)
        }
    }

    private func logTitle(_ entry: AdminLogEntry) -> String {
        [entry.actionText, entry.target].compactMap(\.self).joined(separator: " ")
    }

    private func logSubtitle(_ entry: AdminLogEntry) -> String {
        [entry.admin, entry.time.shownMoment, entry.result].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}
