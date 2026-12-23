import AppCore
import HubKit
import ImportKit
import SwiftUI
import UIKit

/// "Your Own Spotify Key" (D259), only for a server with no key of its own: the steps to make a Spotify
/// app, its Client ID pasted and kept on this phone, then the sign-in. Navinx talks to Spotify from the
/// phone alone. Not in the Flutter app.
struct OwnSpotifyKeyPage: View {
    static let dashboard = URL(string: "https://developer.spotify.com/dashboard")!

    @Environment(AccountModel.self) private var account
    @Environment(\.openLibraryRoute) private var openRoute
    @Environment(\.openURL) private var openURL
    @State private var clientID = SpotifyLinkStore().ownClientID ?? ""

    private var savedClientID: String? {
        SpotifyKeyClient.isClientID(clientID) ? clientID.lowercased() : nil
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                // The page's own title, so it moves with the page in a push and a pop (C66).
                PageTitle("Your Own Spotify Key")
                    .padding(.bottom, -16)
                SettingsSection(title: "STEPS") {
                    step(1) {
                        Button("Open Spotify's Dashboard") { openURL(Self.dashboard) }
                            .accessibilityIdentifier("ownKeyDashboard")
                    }
                    SettingsRule(indent: 16)
                    step(2) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Create an app with Web API and this redirect address, then paste its Client ID.")
                                .fixedSize(horizontal: false, vertical: true)
                            HStack {
                                Text(SpotifySignIn.redirectURI)
                                    .font(.system(size: 14, design: .monospaced))
                                    .textSelection(.enabled)
                                Spacer()
                                Button("Copy") { UIPasteboard.general.string = SpotifySignIn.redirectURI }
                                    .accessibilityIdentifier("ownKeyCopy")
                            }
                            HStack {
                                TextField("Client ID", text: $clientID)
                                    .font(.system(size: 14, design: .monospaced))
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .accessibilityIdentifier("ownKeyField")
                                PasteButton(payloadType: String.self) { strings in
                                    guard let text = strings.first?.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
                                    Task { @MainActor in clientID = text }
                                }
                                .labelStyle(.titleOnly)
                                .buttonBorderShape(.capsule)
                                .accessibilityIdentifier("ownKeyPaste")
                            }
                            if !clientID.isEmpty, savedClientID == nil {
                                Text("A Client ID has 32 letters and numbers.")
                                    .font(.system(size: 12))
                                    .foregroundStyle(.red)
                            }
                        }
                    }
                    SettingsRule(indent: 16)
                    step(3) {
                        Button("Sign In to Spotify") {
                            guard let savedClientID else { return }
                            openRoute(.importSpotify(.read(clientID: savedClientID, isServerKey: false)))
                        }
                        .disabled(savedClientID == nil)
                        .accessibilityIdentifier("ownKeySignIn")
                    }
                }
                Text("Navinx talks to Spotify from this iPhone only. Nothing is sent to your server.")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.secondaryText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 32)
                    .padding(.top, -12)
                if SpotifyLinkStore().ownClientID != nil || !clientID.isEmpty {
                    SettingsSection(title: "") {
                        SettingsRow(title: "Forget This Key", titleColor: Color(hex: 0xFF3B30), action: forget) {
                            SettingsGlyph("key.fill", colors: gradient(0xFF3B30, 0xFF453A))
                        }
                        .accessibilityIdentifier("ownKeyForget")
                    }
                }
            }
            .padding(.bottom, 40)
        }
        .background(Palette.background)
        .ownPageTitle("Your Own Spotify Key")
        .onChange(of: clientID) { _, text in
            // Kept as soon as it is one; anything else isn't kept.
            let store = SpotifyLinkStore()
            if SpotifyKeyClient.isClientID(text) {
                store.ownClientID = text
            } else if store.ownClientID != nil {
                store.ownClientID = nil
            }
        }
    }

    private func step<Content: View>(_ number: Int, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("\(number).")
                .font(.system(size: 16, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(Palette.secondaryText)
            content()
                .font(.system(size: 16))
                .tint(Palette.accent)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    /// The pasted Client ID goes, and this server's Spotify sign-in made with it.
    private func forget() {
        let store = SpotifyLinkStore()
        if let profile = account.active, let saved = store.ownClientID, store.isConnected(profile, clientID: saved) {
            store.remove(profile.id)
        }
        store.ownClientID = nil
        clientID = ""
    }
}
