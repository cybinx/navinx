import AppCore
import AppKit
import SubsonicKit
import SwiftUI

/// The iPhone's sign-in screen (`Navinx/Auth/LoginView.swift`) on the Mac: the same fields, switch, chips,
/// error card, links and texts, in the window's middle. The same screen edits a saved login (Edit Server, D139).
struct LoginView: View {
    @Environment(AccountModel.self) private var account
    @Environment(ToastCenter.self) private var toasts

    /// The saved login being edited (Edit Server), or nil for the sign-in screen.
    var editing: ServerProfile?
    /// Called once an edited login has connected.
    var onEdited: () -> Void = {}

    private enum Field: Hashable { case server, username, password, profileName }

    @State private var serverURL = ""
    @State private var username = ""
    @State private var password = ""
    @State private var profileName = ""
    @State private var sendsPlainPassword = false
    @State private var showsMoreOptions = false
    @State private var fieldErrors: [Field: String] = [:]
    @State private var failureMessage: String?
    /// The https address tried for one typed without a scheme, and the http one offered instead (N109).
    @State private var httpChoice: PlainHTTPChoice?
    @State private var isConnecting = false
    @FocusState private var focus: Field?

    private var isLoading: Bool { editing == nil ? account.state == .authenticating : isConnecting }

    /// Editing, the screen's own error; else the account's last failure, whatever started it (Connect or a saved
    /// login's chip).
    private var shownError: String? {
        if editing != nil { return failureMessage }
        return account.state == .error ? account.error : nil
    }

    private var target: ServerProfile? { editing ?? account.prefill }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                Image("Logo")
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(.primary)
                    .frame(width: 80, height: 80)
                    .accessibilityHidden(true)
                Text("Navinx")
                    .font(.system(size: 30, weight: .bold))
                    .tracking(-0.5)
                    .padding(.top, 24)
                Text("Connect to your Subsonic server")
                    .font(.system(size: 14))
                    .foregroundStyle(Color(hex: 0x8E8E93))
                    .padding(.top, 6)

                if editing == nil {
                    SavedProfilesChips()
                        .padding(.top, 20)
                }

                form
                    .padding(.top, 16)
            }
            .frame(maxWidth: 420)
            .padding(32)
            .frame(maxWidth: .infinity)
        }
        .background(Palette.background)
        .onSubmit(next)
        .onChange(of: target, initial: true) {
            guard let profile = target else { return }
            serverURL = profile.serverURL
            username = profile.username
            password = account.savedPassword(for: profile) ?? ""
            profileName = profile.name ?? ""
            sendsPlainPassword = profile.sendsPlainPassword
            if !profileName.isEmpty { showsMoreOptions = true }
        }
    }

    private var form: some View {
        VStack(spacing: 0) {
            FormField(
                label: "Server URL", systemImage: "globe", text: $serverURL, field: .server, focus: $focus,
                hint: "https://your-server.com", contentType: .URL, error: fieldErrors[.server]
            )
            if SignInFailure.isPlainHTTPOffNetwork(serverURL) {
                InsecureHTTPWarning().padding(.top, 8)
            }
            FormField(
                label: "Username", systemImage: "person", text: $username, field: .username, focus: $focus,
                contentType: .username, error: fieldErrors[.username]
            )
            .padding(.top, 14)
            FormField(
                label: "Password", systemImage: "lock", text: $password, field: .password, focus: $focus,
                isSecure: true, contentType: .password, error: fieldErrors[.password]
            )
            .padding(.top, 14)

            HStack(spacing: 12) {
                Toggle("Legacy Authentication", isOn: $sendsPlainPassword)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(Palette.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Legacy Authentication").font(.system(size: 13))
                    Text("Use for older Subsonic servers").font(.system(size: 11)).foregroundStyle(Palette.secondaryText)
                }
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
            .padding(.top, 14)
            Text(SignInText.legacyFootnote)
                .font(.system(size: 11))
                .foregroundStyle(Palette.secondaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 6)

            Button {
                withAnimation(.snappy) { showsMoreOptions.toggle() }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: showsMoreOptions ? "chevron.down" : "chevron.right")
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: 16)
                    Text("Advanced Options").font(.system(size: 13, weight: .semibold))
                    Spacer()
                }
                .foregroundStyle(.primary)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .padding(.top, 20)

            if showsMoreOptions {
                FormField(
                    label: "Profile Name (Optional)", systemImage: "tag", text: $profileName,
                    field: .profileName, focus: $focus, hint: "e.g. Home, Work, VPN"
                )
                .padding(.top, 14)
            }

            if let shownError {
                SignInFailureCard(message: shownError) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(shownError, forType: .string)
                    toasts.show("Error copied to clipboard")
                }
                .padding(.top, 20)
                // Only under the failure it answers.
                if let httpChoice, httpChoice.failure == shownError {
                    PlainHTTPOffer(choice: httpChoice) {
                        // The failure showing goes; the next one shows.
                        account.dismissError()
                        serverURL = httpChoice.address
                    }
                    .padding(.top, 10)
                }
            }

            Button(action: login) {
                ZStack {
                    if isLoading {
                        ProgressView().controlSize(.small).tint(.white)
                    } else {
                        Text("Connect").font(.system(size: 15, weight: .semibold))
                    }
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, minHeight: 40)
                .background(Palette.accent.opacity(isLoading ? 0.5 : 1), in: .rect(cornerRadius: 10))
                .contentShape(.rect(cornerRadius: 10))
            }
            .buttonStyle(.plain)
            .disabled(isLoading)
            .keyboardShortcut(.defaultAction)
            .padding(.top, shownError == nil ? 20 : 14)
            .accessibilityIdentifier("connect")

            if editing == nil {
                HStack(spacing: 24) {
                    Link("Help", destination: PublicPages.support)
                    Link("Privacy Policy", destination: PublicPages.privacyPolicy)
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Palette.secondaryText)
                .frame(maxWidth: .infinity)
                .padding(.top, 18)
            }
        }
        .onChange(of: [serverURL, username, password, profileName]) {
            failureMessage = nil
            httpChoice = nil
        }
    }

    private func next() {
        switch focus {
        case .server: focus = .username
        case .username: focus = .password
        case .password, .profileName: if !isLoading { login() }
        case nil: break
        }
    }

    /// As the iPhone's: the form's checks, then the account's sign-in.
    private func login() {
        let typed = ServerConfig.typed(serverURL)
        let url = typed?.address ?? ""
        let user = username.trimmingCharacters(in: .whitespaces)
        var errors: [Field: String] = [:]
        if serverURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            errors[.server] = "Please enter server URL"
        } else if typed == nil {
            errors[.server] = "URL must start with http:// or https://"
        }
        if user.isEmpty { errors[.username] = "Please enter username" }
        if password.isEmpty { errors[.password] = "Please enter password" }
        fieldErrors = errors
        guard errors.isEmpty else { return }

        failureMessage = nil
        httpChoice = nil
        focus = nil
        let name = profileName.trimmingCharacters(in: .whitespaces)
        let editing = editing
        let replacing = AccountModel.replaced(editing: editing, prefill: account.prefill, serverURL: url, username: user)
        if editing != nil { isConnecting = true }
        Task {
            let outcome = await account.signIn(
                serverURL: url,
                username: user,
                password: password,
                sendsPlainPassword: sendsPlainPassword,
                profileName: name.isEmpty ? nil : name,
                replacing: replacing
            )
            isConnecting = false
            if case .failed(let message) = outcome {
                failureMessage = message
                if typed?.assumedHTTPS == true {
                    httpChoice = account.plainHTTPChoice(tried: url, message: message).map { PlainHTTPChoice(tried: url, address: $0, failure: message) }
                }
            } else if outcome == .superseded {
                // Something newer took over: the edit wasn't saved.
            } else if editing != nil, account.approval != nil {
                onEdited()
            } else if editing != nil, let active = account.active {
                onEdited()
                toasts.show("Connected to \(active.shownServerName)", checkmark: true)
            }
        }
    }
}

/// The iPhone's error card: icon, message, copy button and a hint, coloured by the kind of error.
private struct SignInFailureCard: View {
    let message: String
    let copy: () -> Void

    var body: some View {
        let kind = SignInFailure.kind(of: message)
        let color = kind.isRed ? Palette.accentRed : Palette.orange
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: kind.systemImage)
                    .font(.system(size: 16))
                    .foregroundStyle(color)
                    .frame(width: 20)
                Text(message)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(color)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button(action: copy) {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 13))
                        .foregroundStyle(color.opacity(0.7))
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Copy error")
            }
            if let hint = kind.hint {
                Text(hint)
                    .font(.system(size: 12))
                    .foregroundStyle(color.opacity(0.85))
                    .padding(.leading, 30)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(color.opacity(0.08), in: .rect(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(color.opacity(0.35)) }
    }
}

/// What was tried for an address typed without a scheme, and the same address with http (N109).
struct PlainHTTPChoice: Equatable {
    let tried: String
    let address: String
    /// The failure's message, which it stands under.
    let failure: String
}

/// The iPhone's offer under a failed sign-in at an address typed without a scheme (N109, D408): https was tried, and
/// http is the person's to choose. Choosing only fills the field in, where the "Insecure HTTP" warning then shows;
/// nothing is sent until they connect.
struct PlainHTTPOffer: View {
    let choice: PlainHTTPChoice
    let choose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Navinx tried \(choice.tried). If your server doesn't use https, you can choose http.")
                .font(.system(size: 12))
                .foregroundStyle(Palette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            Button("Use \(choice.address)", action: choose)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Palette.accent)
                .buttonStyle(.plain)
                .accessibilityIdentifier("usePlainHTTP")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The saved logins as chips (click to connect, × to delete, asking first), as on the iPhone.
private struct SavedProfilesChips: View {
    @Environment(AccountModel.self) private var account
    @State private var removing: ServerProfile?

    var body: some View {
        if !account.savedProfiles.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Text("Saved Profiles")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                FlowLayout(spacing: 8, runSpacing: 8) {
                    ForEach(account.savedProfiles) { profile in
                        chip(profile)
                    }
                }
                .padding(.top, 8)
                Text("Click a profile to connect • click × to delete")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .padding(.top, 4)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .disabled(account.state == .authenticating)
            .removeServerAlert($removing)
        }
    }

    private func chip(_ profile: ServerProfile) -> some View {
        HStack(spacing: 8) {
            Button {
                Task { await account.switchTo(profile) }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "person.crop.circle").font(.system(size: 15))
                    Text(profile.chipLabel).font(.system(size: 13, weight: .medium)).lineLimit(1)
                }
            }
            .buttonStyle(.plain)
            .help("\(profile.username) – \(profile.serverURL)")
            Button {
                removing = profile
            } label: {
                Image(systemName: "xmark.circle").font(.system(size: 13))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Delete \(profile.chipLabel)")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Color.secondary.opacity(0.5)) }
    }
}

/// Texts the sign-in screen and Add Server share (C54), as the iPhone's.
enum SignInText {
    /// Under Legacy Authentication: it puts the password itself in every request.
    static let legacyFootnote = "Sends your password with every request. Turn on only if your server needs it."
}
