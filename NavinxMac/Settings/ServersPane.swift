import AppCore
import ImportKit
import SwiftUI

/// The iPhone's Servers page (`Navinx/Settings/ServerSettingsPage.swift`): the active server's card, the saved
/// servers with Manage and Add Server, the server's add-ons' lights (`ServerAddOnsSection`, shared with the
/// iPhone), the import (its pages open in the main window, M6), and Sign Out.
struct ServersPane: View {
    @Environment(AccountModel.self) private var account
    @Environment(OpenAccount.self) private var open
    @Environment(\.openWindow) private var openWindow

    @State private var showsSwitcher = false
    @State private var addingServer = false
    @State private var confirmingLogout = false
    @State private var missing = MissingMusicModel()
    @State private var showsMissingBar = true

    private var openInMainWindow: OpenInMainWindow { OpenInMainWindow(open: open, openWindow: openWindow) }

    var body: some View {
        VStack(spacing: 24) {
            ActiveServerCard(onSwitch: { showsSwitcher = true })
            savedServers
            importSection
            ServerAddOnsSection()
            SettingsSection(title: "ACCOUNT") {
                SettingsRow(title: "Sign Out", titleColor: Color(hex: 0xFF3B30), action: { confirmingLogout = true }) {
                    SettingsGlyph("person.crop.circle.badge.xmark", colors: gradient(0xFF3B30, 0xFF453A))
                }
            }
        }
        .sheet(isPresented: $showsSwitcher) {
            ServerPickerSheet(onAddServer: { addingServer = true })
        }
        .sheet(isPresented: $addingServer) {
            AddServerView()
        }
        .signOutAlert(isPresented: $confirmingLogout)
        .onAppear {
            missing.load(account: account.active?.accountKey.mark)
            showsMissingBar = !MissingBarSetting.isHidden(profile: account.active?.id.uuidString)
        }
        .task { pageNote("servers: import section \(account.active != nil), missing music row \(!missing.list.isEmpty), add-ons section shown") }
    }

    /// The iPhone's IMPORT section (C75, D254, C117): Import Music…, Missing Music while anything is missing, and
    /// the Library's bar for missing songs. Signed out (Settings opens without an account on a Mac) it has nothing
    /// to open.
    @ViewBuilder
    private var importSection: some View {
        if account.active != nil {
            SettingsSection(title: "IMPORT") {
                SettingsRow(title: "Import Music…", subtitle: "From Apple Music or Spotify", action: { openInMainWindow(.importMusic) }) {
                    SettingsGlyph("square.and.arrow.down", colors: gradient(0x5856D6, 0x7B68EE))
                } trailing: {
                    ImportChevron()
                }
                if !missing.list.isEmpty {
                    SettingsRule()
                    SettingsRow(title: "Missing Music", subtitle: ImportMusicPage.missingSubtitle(missing.list), action: { openInMainWindow(.missingMusic) }) {
                        SettingsGlyph("questionmark.circle", colors: gradient(0xFF9500, 0xFFB340))
                    } trailing: {
                        ImportChevron()
                    }
                }
                SettingsRule()
                SettingsSwitchRow(
                    title: "Missing Songs in Library", subtitle: "A bar under Your Library's title",
                    isOn: Binding(
                        get: { showsMissingBar },
                        set: { shows in
                            showsMissingBar = shows
                            MissingBarSetting.setHidden(!shows, profile: account.active?.id.uuidString)
                        }
                    )
                ) {
                    SettingsGlyph("rectangle.topthird.inset.filled", colors: gradient(0xFF9500, 0xFFB340))
                }
            }
        }
    }

    private var savedServers: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("SAVED SERVERS")
                    .font(.system(size: 12, weight: .semibold))
                    .tracking(0.5)
                    .foregroundStyle(Palette.secondaryText)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                Button("Manage") { showsSwitcher = true }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Palette.accent)
                    .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 8)

            VStack(spacing: 0) {
                let profiles = account.switcherProfiles
                ForEach(profiles) { profile in
                    SavedServerRow(profile: profile, isActive: profile.id == account.active?.id)
                    if profile.id != profiles.last?.id { SettingsRule(indent: 0) }
                }
                SettingsRule(indent: 0)
                Button {
                    addingServer = true
                } label: {
                    HStack(spacing: 16) {
                        Image(systemName: "plus")
                            .font(.system(size: 20))
                            .frame(width: 34)
                        Text("Add Server")
                            .font(.system(size: 14, weight: .semibold))
                        Spacer()
                        Image(systemName: "chevron.forward")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Palette.secondaryText)
                    }
                    .foregroundStyle(Palette.accent)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 48)
                    .contentShape(.rect)
                }
                .buttonStyle(SettingsRowButtonStyle())
                .disabled(!account.canAddServer)
                .opacity(account.canAddServer ? 1 : 0.4)
            }
            .background(Palette.surface)
            .clipShape(.rect(cornerRadius: 14))
            .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(Palette.hairline) }
            .padding(.horizontal, 16)
            if !account.canAddServer {
                Text(AccountModel.limitMessage)
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.secondaryText)
                    .padding(.horizontal, 32)
                    .padding(.top, 6)
            }
        }
    }
}

/// The active server: its name, state, address, user, home network address and version; Switch.
private struct ActiveServerCard: View {
    let onSwitch: () -> Void

    @Environment(AccountModel.self) private var account
    @Environment(\.colorScheme) private var colorScheme

    private enum Status {
        case connected, connecting, offline

        var title: String {
            switch self {
            case .connected: "CONNECTED"
            case .connecting: "CONNECTING"
            case .offline: "OFFLINE"
            }
        }

        var color: Color { self == .connected ? Palette.green : Palette.orange }
    }

    private var status: Status {
        switch account.state {
        case .authenticated: .connected
        case .authenticating: .connecting
        default: .offline
        }
    }

    var body: some View {
        let profile = account.active
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                RoundedRectangle(cornerRadius: 14)
                    .fill(Palette.serverGradient)
                    .frame(width: 48, height: 48)
                    .overlay {
                        Image(systemName: "server.rack")
                            .font(.system(size: 22, weight: .medium))
                            .foregroundStyle(.white)
                    }
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(profile?.shownServerName ?? "Navidrome / Subsonic")
                            .font(.system(size: 17, weight: .bold))
                            .lineLimit(1)
                        badge
                    }
                    Text(profile?.displayURL ?? "Not Connected")
                        .font(.system(size: 13))
                        .foregroundStyle(Palette.secondaryText)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Button(action: onSwitch) {
                    Label("Switch", systemImage: "arrow.left.arrow.right")
                        .font(.system(size: 13, weight: .semibold))
                }
                .buttonStyle(.bordered)
                .tint(Palette.accent)
            }
            .padding(16)

            if let profile {
                Rectangle().fill(Palette.divider).frame(height: 0.5)
                HStack(spacing: 6) {
                    detail("person.crop.circle", profile.username, size: 12, weight: .medium, strong: true)
                    if let lan = profile.homeNetworkURL, !lan.isEmpty {
                        Spacer(minLength: 8)
                        detail("house", "LAN: \(lan)", size: 11)
                    }
                    if let version = profile.serverVersion, !version.isEmpty {
                        Spacer(minLength: 8)
                        detail("number", "v\(version)", size: 12).layoutPriority(1)
                    }
                    if profile.homeNetworkURL?.isEmpty ?? true, profile.serverVersion?.isEmpty ?? true {
                        Spacer(minLength: 0)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
        }
        .background(Palette.surface, in: .rect(cornerRadius: 16))
        .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(Palette.hairline) }
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.2 : 0.04), radius: 5, y: 3)
        .padding(.horizontal, 16)
    }

    private var badge: some View {
        HStack(spacing: 4) {
            Circle().fill(status.color).frame(width: 6, height: 6)
            Text(status.title)
                .font(.system(size: 9, weight: .bold))
                .tracking(0.3)
                .foregroundStyle(status.color)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(status.color.opacity(0.15), in: .rect(cornerRadius: 6))
        .fixedSize()
        .accessibilityElement(children: .combine)
    }

    private func detail(_ systemImage: String, _ text: String, size: CGFloat, weight: Font.Weight = .regular, strong: Bool = false) -> some View {
        HStack(spacing: 5) {
            Image(systemName: systemImage)
                .font(.system(size: 12))
                .foregroundStyle(.primary.opacity(0.45))
            Text(text)
                .font(.system(size: size, weight: weight))
                .foregroundStyle(.primary.opacity(strong ? 0.8 : 0.5))
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }
}

/// One saved server: click another to switch to it.
private struct SavedServerRow: View {
    let profile: ServerProfile
    let isActive: Bool

    @Environment(AccountModel.self) private var account

    var body: some View {
        Button {
            guard !isActive else { return }
            let account = account
            Task { await account.switchTo(profile) }
        } label: {
            HStack(spacing: 16) {
                RoundedRectangle(cornerRadius: 8)
                    .fill(LinearGradient(colors: gradient(0x6366F1, 0x8B5CF6), startPoint: .leading, endPoint: .trailing))
                    .frame(width: 34, height: 34)
                    .overlay {
                        Image(systemName: "server.rack")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(.white)
                    }
                VStack(alignment: .leading, spacing: 2) {
                    Text(profile.shownServerName)
                        .font(.system(size: 15, weight: isActive ? .bold : .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(profile.displayURL)
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.secondaryText)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                if isActive {
                    Text("ACTIVE")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Palette.green)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Palette.green.opacity(0.15), in: .rect(cornerRadius: 8))
                } else {
                    Image(systemName: "arrow.left.arrow.right")
                        .font(.system(size: 15))
                        .foregroundStyle(.primary.opacity(0.38))
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .contentShape(.rect)
        }
        .buttonStyle(SettingsRowButtonStyle())
    }
}
