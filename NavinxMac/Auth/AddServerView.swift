import AppCore
import SubsonicKit
import SwiftUI

/// The iPhone's Add Server page (`Navinx/Auth/AddServerView.swift`) as a sheet: the same card, fields, advanced
/// switch, error banner and texts.
struct AddServerView: View {
    @Environment(AccountModel.self) private var account
    @Environment(ToastCenter.self) private var toasts
    @Environment(\.dismiss) private var dismiss

    private enum Field: Hashable { case name, server, lan, username, password }

    @State private var profileName = ""
    @State private var serverURL = ""
    @State private var homeNetworkURL = ""
    @State private var username = ""
    @State private var password = ""
    @State private var sendsPlainPassword = false
    @State private var showAdvanced = false
    @State private var isConnecting = false
    @State private var errorMessage: String?
    /// https was tried for an address typed without a scheme, and failed: http, to choose (N109).
    @State private var httpChoice: PlainHTTPChoice?
    @State private var fieldErrors: [Field: String] = [:]
    @FocusState private var focus: Field?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if let errorMessage {
                        errorBanner(errorMessage).padding(.bottom, 16)
                        if let httpChoice {
                            PlainHTTPOffer(choice: httpChoice) {
                                self.errorMessage = nil
                                serverURL = httpChoice.address
                            }
                            .padding(.bottom, 16)
                        }
                    }
                    form
                }
                .padding(20)
            }
            .background(Palette.background)
            .navigationTitle("Add Server")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                }
            }
            .onSubmit(next)
            .onChange(of: serverURL) { httpChoice = nil }
        }
        .frame(minWidth: 460, minHeight: 560)
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Subsonic / Navidrome Details")
                .font(.system(size: 15, weight: .bold))
            FormField(
                label: "Profile Name (Optional)", systemImage: "tag", text: $profileName, field: .name,
                focus: $focus, style: .filled, hint: "e.g. Home"
            )
            .padding(.top, 14)
            FormField(
                label: "Server URL *", systemImage: "link", text: $serverURL, field: .server, focus: $focus,
                style: .filled, hint: "https://music.example.com", contentType: .URL, error: fieldErrors[.server]
            )
            .padding(.top, 12)
            if SignInFailure.isPlainHTTPOffNetwork(serverURL) {
                InsecureHTTPWarning().padding(.top, 8)
            }
            FormField(
                label: "LAN Server URL (Optional)", systemImage: "wifi", text: $homeNetworkURL, field: .lan,
                focus: $focus, style: .filled, hint: "e.g. http://192.168.1.5:4533"
            )
            .padding(.top, 12)
            FormField(
                label: "Username *", systemImage: "person", text: $username, field: .username, focus: $focus,
                style: .filled, contentType: .username, error: fieldErrors[.username]
            )
            .padding(.top, 12)
            FormField(
                label: "Password *", systemImage: "lock", text: $password, field: .password, focus: $focus,
                style: .filled, isSecure: true, eyeShowsHiddenState: true, contentType: .password,
                error: fieldErrors[.password]
            )
            .padding(.top, 12)

            Button {
                withAnimation(.snappy) { showAdvanced.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: showAdvanced ? "chevron.down" : "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .frame(width: 14)
                    Text("Advanced Settings").font(.system(size: 12, weight: .semibold))
                    Spacer()
                }
                .foregroundStyle(Palette.accent)
                .padding(.vertical, 6)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .padding(.top, 14)

            if showAdvanced {
                Toggle(isOn: $sendsPlainPassword) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Legacy Authentication").font(.system(size: 13))
                        Text("Required for older Subsonic API implementations")
                            .font(.system(size: 11))
                            .foregroundStyle(Palette.secondaryText)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .toggleStyle(.switch)
                .tint(Palette.accent)
                .padding(12)
                .background(Palette.fieldFill, in: .rect(cornerRadius: 10))
                .padding(.top, 8)
                Text(SignInText.legacyFootnote)
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
                    .padding(.top, 6)
            }

            Button(action: connect) {
                ZStack {
                    if isConnecting {
                        ProgressView().controlSize(.small).tint(.white)
                    } else {
                        Text("Connect & Save Server").font(.system(size: 14, weight: .bold))
                    }
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, minHeight: 40)
                .background(Palette.accent.opacity(isConnecting ? 0.5 : 1), in: .rect(cornerRadius: 12))
                .contentShape(.rect(cornerRadius: 12))
            }
            .buttonStyle(.plain)
            .disabled(isConnecting)
            .keyboardShortcut(.defaultAction)
            .padding(.top, 20)
            .accessibilityIdentifier("connectAndSave")
        }
        .padding(20)
        .background(Palette.surface, in: .rect(cornerRadius: 16))
        .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(Palette.hairline) }
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.circle")
                .font(.system(size: 16))
                .foregroundStyle(.red)
            VStack(alignment: .leading, spacing: 2) {
                Text("Connection Error")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.red)
                Text(message)
                    .font(.system(size: 11))
                    .foregroundStyle(Color(light: 0xB71C1C, dark: 0xEF9A9A))
                    .textSelection(.enabled)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(Color.red.opacity(0.12), in: .rect(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Color.red.opacity(0.3)) }
        .accessibilityElement(children: .combine)
    }

    private func next() {
        switch focus {
        case .name: focus = .server
        case .server: focus = .lan
        case .lan: focus = .username
        case .username: focus = .password
        case .password: if !isConnecting { connect() }
        case nil: break
        }
    }

    /// As the iPhone's: the checks, an address without a scheme taken as https (N109), then the account's sign-in.
    private func connect() {
        var errors: [Field: String] = [:]
        let typed = ServerConfig.typed(serverURL)
        if serverURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            errors[.server] = "Server URL *"
        } else if typed == nil {
            errors[.server] = "URL must start with http:// or https://"
        }
        if username.trimmingCharacters(in: .whitespaces).isEmpty { errors[.username] = "Username *" }
        if password.isEmpty { errors[.password] = "Password *" }
        fieldErrors = errors
        guard errors.isEmpty, let typed else { return }

        let url = typed.address
        let user = username.trimmingCharacters(in: .whitespaces)
        let name = profileName.trimmingCharacters(in: .whitespaces)
        let lan = homeNetworkURL.trimmingCharacters(in: .whitespaces)

        focus = nil
        isConnecting = true
        errorMessage = nil
        httpChoice = nil
        Task {
            let outcome = await account.signIn(
                serverURL: url,
                homeNetworkURL: lan,
                username: user,
                password: password,
                sendsPlainPassword: sendsPlainPassword,
                profileName: name.isEmpty ? nil : name
            )
            switch outcome {
            case .failed(let failure):
                isConnecting = false
                errorMessage = failure
                if typed.assumedHTTPS {
                    httpChoice = account.plainHTTPChoice(tried: url, message: failure).map { PlainHTTPChoice(tried: url, address: $0, failure: failure) }
                }
            case .superseded:
                isConnecting = false
            case .done:
                dismiss()
                if account.approval == nil {
                    toasts.show("Connected to \(name.isEmpty ? user : name)", checkmark: true)
                }
            }
        }
    }
}

/// Edit Server (D139): the sign-in screen filled in with a saved login, in a sheet with Cancel.
struct EditServerSheet: View {
    let profile: ServerProfile
    var onConnected: () -> Void = {}

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            LoginView(editing: profile) {
                dismiss()
                onConnected()
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                }
            }
        }
        .frame(minWidth: 480, minHeight: 600)
    }
}
