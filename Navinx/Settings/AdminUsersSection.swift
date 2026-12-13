import HubKit
import SubsonicKit
import SwiftUI

/// The Admin tab's users (C112): New User, then every account on the server from Navidrome's own user list,
/// read as the signed-in administrator (`ServerUsers`). Where the server's add-on approves devices, each
/// account with an email has Invite: the server's own invite sheet opens for it, with that address. A row opens
/// the person's page (C115), with their devices' count and warning mark where the add-on approves devices.
struct AdminUsersSection: View {
    enum Load: Equatable {
        case loading
        case loaded([ServerUser])
        case failed(String)
    }

    /// Whether the server's invite is there (its waiting screen was served).
    let canInvite: Bool
    let devices: AdminDevicesModel
    let invite: (ServerUser) async -> Void

    @Environment(AccountModel.self) private var account
    @Environment(HubModel.self) private var hub
    @Environment(\.openLibraryRoute) private var openRoute
    @State private var load: Load = .loading
    @State private var isCreating = false

    /// What marks an invite on its way for `user` (`HubModel.post`'s control).
    static func inviteControl(_ user: ServerUser) -> String { "invite-" + user.username }

    var body: some View {
        SettingsSection(title: "USERS") {
            SettingsRow(title: "New User", action: account.isOffline ? nil : { isCreating = true }) {
                SettingsGlyph.accent("person.badge.plus")
            }
            .accessibilityIdentifier("adminNewUser")
            switch load {
            case .loading:
                SettingsRule()
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: 48)
            case .failed(let message):
                SettingsRule()
                SettingsRow(title: "Couldn't load the users", subtitle: message) {
                    SettingsGlyph("person.2.fill", colors: gradient(0x8E8E93, 0xAEAEB2))
                } trailing: {
                    Button("Try Again") { Task { await reload() } }
                        .accessibilityIdentifier("adminUsersRetry")
                }
            case .loaded(let users):
                ForEach(users) { user in
                    SettingsRule()
                    row(user)
                }
            }
        }
        .task(id: account.client.map(HubIdentity.init)) { await reload() }
        .onChange(of: devices.usersRevision) { Task { await reload() } }
        .sheet(isPresented: $isCreating) {
            NewUserSheet(canInvite: canInvite) { made, andInvite in
                await reload()
                guard andInvite, case .loaded(let users) = load,
                      let user = users.first(where: { $0.username.caseInsensitiveCompare(made.username) == .orderedSame })
                else { return }
                // The server's invite sheet opens once this one has gone.
                try? await Task.sleep(for: .milliseconds(600))
                await invite(user)
            }
        }
    }

    private func row(_ user: ServerUser) -> some View {
        let count = devices.devices?.approved(of: user.username).count ?? 0
        let details = [user.username, user.email ?? "No email", user.isAdmin ? "Admin" : nil,
                       count > 0 ? (count == 1 ? "1 device" : "\(count) devices") : nil].compactMap(\.self)
        let open = { openRoute(.adminPerson(AdminPersonRoute(user: user, model: devices))) }
        // The row opens the person; Invite beside it is a button of its own (one inside the row's wouldn't take taps).
        return HStack(spacing: 0) {
            SettingsRow(title: user.name, subtitle: details.joined(separator: " · "), action: open) {
                SettingsGlyph(user.isAdmin ? "person.badge.key.fill" : "person.fill", colors: gradient(0x5E5CE6, 0x7D7AFF))
            } trailing: {
                AdminWarningMark(warnings: devices.devices?.warnings(of: user.username) ?? [])
            }
            .accessibilityIdentifier("adminPerson-\(user.username)")
            inviteButton(user)
            ImportChevron()
                .padding(.trailing, 16)
                .contentShape(.rect)
                .onTapGesture(perform: open)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("adminUser-\(user.username)")
    }

    @ViewBuilder
    private func inviteButton(_ user: ServerUser) -> some View {
        if canInvite, user.email != nil {
            if hub.root?.sending == Self.inviteControl(user) {
                ProgressView()
            } else {
                Button("Invite") { Task { await invite(user) } }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .controlSize(.small)
                    .foregroundStyle(Palette.accent)
                    .fixedSize() // beside the labels' full width it would wrap to nothing
                    .disabled(account.isOffline || hub.root?.isSending == true)
                    .accessibilityIdentifier("adminInvite-\(user.username)")
            }
        }
    }

    private func reload() async {
        guard let client = account.client, !account.isOffline else {
            load = .failed(ServerUsersError.unreachable.message)
            return
        }
        if case .failed = load { load = .loading }
        do {
            load = .loaded(try await ServerUsers(client: client).list())
        } catch {
            load = .failed(error.message)
        }
    }
}

/// New User: Navidrome's web UI's form (username, name, email, password typed by the administrator, who
/// sends it to the person; Admin off), made with Navidrome's own API as the signed-in administrator.
struct NewUserSheet: View {
    let canInvite: Bool
    /// The account made, and whether its invite is to follow.
    let made: (NewServerUser, Bool) async -> Void

    @Environment(AccountModel.self) private var account
    @Environment(ToastCenter.self) private var toasts
    @Environment(\.dismiss) private var dismiss
    @State private var form = NewServerUser()
    @State private var problem: String?
    @State private var isSending = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Username", text: $form.username)
                        .textContentType(.username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("newUserUsername")
                    TextField("Name", text: $form.name)
                        .textContentType(.name)
                        .accessibilityIdentifier("newUserName")
                    TextField("Email", text: $form.email)
                        .textContentType(.emailAddress)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("newUserEmail")
                    SecureField("Password", text: $form.password)
                        .textContentType(.newPassword)
                        .accessibilityIdentifier("newUserPassword")
                    Toggle("Admin", isOn: $form.isAdmin)
                        .accessibilityIdentifier("newUserAdmin")
                } footer: {
                    if let problem {
                        Text(problem)
                            .foregroundStyle(.red)
                            .accessibilityIdentifier("newUserProblem")
                    } else {
                        Text("Send them their username and password yourself.")
                    }
                }
                if canInvite {
                    Section {
                        Button("Create and Send Invite") { Task { await create(andInvite: true) } }
                            .disabled(isSending || form.email.trimmingCharacters(in: .whitespaces).isEmpty)
                            .accessibilityIdentifier("newUserCreateAndInvite")
                    } footer: {
                        Text("The invite mails a code for their phone to the email above.")
                    }
                }
            }
            .navigationTitle("New User")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isSending {
                        ProgressView()
                    } else {
                        Button("Create") { Task { await create(andInvite: false) } }
                            .accessibilityIdentifier("newUserCreate")
                    }
                }
            }
            .onChange(of: form) { problem = nil }
        }
        .interactiveDismissDisabled(isSending)
    }

    private func create(andInvite: Bool) async {
        guard !isSending else { return }
        if let found = form.problem { problem = found; return }
        guard let client = account.client, !account.isOffline else { problem = ServerUsersError.unreachable.message; return }
        isSending = true
        defer { isSending = false }
        do {
            try await ServerUsers(client: client).create(form)
            let shown = form.name.trimmingCharacters(in: .whitespacesAndNewlines)
            toasts.show("Created \(shown).", checkmark: true)
            let made = form
            dismiss()
            await self.made(made, andInvite)
        } catch {
            problem = error.message
        }
    }
}
