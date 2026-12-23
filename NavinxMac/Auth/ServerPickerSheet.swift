import AppCore
import SwiftUI

/// The iPhone's server switcher (`Navinx/Auth/ServerPickerSheet.swift`) as a sheet: switch, add, edit, rename
/// and remove servers, sign out. The same cards, menu and texts.
struct ServerPickerSheet: View {
    @Environment(AccountModel.self) private var account
    @Environment(ToastCenter.self) private var toasts
    @Environment(\.dismiss) private var dismiss

    /// Opens Add Server once this sheet has gone.
    let onAddServer: () -> Void

    @State private var switchingID: ServerProfile.ID?
    @State private var renaming: ServerProfile?
    @State private var editing: ServerProfile?
    @State private var newName = ""
    @State private var removing: ServerProfile?
    @State private var confirmingLogout = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(spacing: 0) {
                    let profiles = account.switcherProfiles
                    if profiles.isEmpty {
                        Text("No servers saved yet")
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 24)
                    }
                    ForEach(profiles) { profile in
                        ServerCard(
                            profile: profile,
                            isActive: profile.id == account.active?.id,
                            isSwitching: switchingID == profile.id,
                            onTap: { switchTo(profile) },
                            onRename: {
                                newName = profile.name ?? profile.shownServerName
                                renaming = profile
                            },
                            onEdit: { editing = profile },
                            onRemove: { removing = profile }
                        )
                        .padding(.bottom, 10)
                    }
                    if !account.canAddServer {
                        Text(AccountModel.limitMessage)
                            .font(.system(size: 11))
                            .foregroundStyle(Palette.secondaryText)
                            .padding(.top, 4)
                    }
                    Divider().padding(.top, 2).padding(.bottom, 4)
                    Button {
                        confirmingLogout = true
                    } label: {
                        HStack(spacing: 14) {
                            Image(systemName: "person.crop.circle.badge.xmark")
                                .font(.system(size: 16))
                                .frame(width: 22)
                            Text("Sign Out").font(.system(size: 13, weight: .semibold))
                            Spacer()
                        }
                        .foregroundStyle(.red)
                        .padding(.horizontal, 4)
                        .frame(minHeight: 36)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
        }
        .frame(minWidth: 440, minHeight: 360)
        .alert("Rename Server Profile", isPresented: isPresented($renaming)) {
            TextField("Enter new name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                let name = newName.trimmingCharacters(in: .whitespaces)
                if let renaming, !name.isEmpty { account.rename(renaming, to: name) }
            }
        }
        .removeServerAlert($removing)
        .sheet(item: $editing) { profile in
            EditServerSheet(profile: profile) { dismiss() }
        }
        .signOutAlert(isPresented: $confirmingLogout)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Switch Server").font(.system(size: 18, weight: .bold))
                Text("Choose a server").font(.system(size: 12)).foregroundStyle(Palette.secondaryText)
            }
            Spacer(minLength: 0)
            Button {
                dismiss()
                onAddServer()
            } label: {
                Label("Add Server", systemImage: "plus").font(.system(size: 13, weight: .semibold))
            }
            .buttonStyle(.bordered)
            .tint(Palette.accent)
            .disabled(!account.canAddServer)
            Button("Done") { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
        .padding(.leading, 20)
        .padding(.trailing, 16)
        .padding(.top, 20)
        .padding(.bottom, 12)
    }

    private func switchTo(_ profile: ServerProfile) {
        guard profile.id != account.active?.id else {
            dismiss()
            return
        }
        switchingID = profile.id
        let account = account
        let toasts = toasts
        Task {
            await account.switchTo(profile)
            if account.state == .authenticated, let active = account.active {
                toasts.show("Connected to \(active.shownServerName)", checkmark: true)
            }
        }
    }

    private func isPresented(_ item: Binding<ServerProfile?>) -> Binding<Bool> {
        Binding(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })
    }
}

/// "Sign Out", asked first, as on the iPhone.
private struct SignOutAlert: ViewModifier {
    @Environment(AccountModel.self) private var account
    @Binding var isPresented: Bool

    func body(content: Content) -> some View {
        content.neutralAlert("Sign Out", isPresented: $isPresented) {
            Button("Cancel", role: .cancel) {}
            Button("Sign Out", role: .destructive) { account.logout() }
        } message: {
            Text(AccountModel.logoutQuestion)
        }
    }
}

/// "Remove Server", asked first, saying when the server's downloads go too and when it signs out (D213).
private struct RemoveServerAlert: ViewModifier {
    @Environment(AccountModel.self) private var account
    @Binding var removing: ServerProfile?

    func body(content: Content) -> some View {
        let item = $removing
        let isPresented = Binding(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })
        content.background {
            Color.clear
                .alert("Remove Server", isPresented: isPresented, presenting: removing) { profile in
                    Button("Cancel", role: .cancel) {}
                    Button("Remove", role: .destructive) { account.delete(profile) }
                } message: { profile in
                    let signOut = account.deleteSignsOut(profile) ? " You'll be signed out of it." : ""
                    let downloads = account.deleteRemovesDownloads(profile) ? " This will also remove its downloads." : ""
                    Text("Are you sure you want to remove \"\(profile.shownServerName)\" from your saved servers?\(signOut)\(downloads)")
                }
                .tint(.primary)
        }
    }
}

extension View {
    func signOutAlert(isPresented: Binding<Bool>) -> some View {
        modifier(SignOutAlert(isPresented: isPresented))
    }

    func removeServerAlert(_ removing: Binding<ServerProfile?>) -> some View {
        modifier(RemoveServerAlert(removing: removing))
    }
}

/// One server in the switcher.
private struct ServerCard: View {
    let profile: ServerProfile
    let isActive: Bool
    let isSwitching: Bool
    let onTap: () -> Void
    let onRename: () -> Void
    let onEdit: () -> Void
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            RoundedRectangle(cornerRadius: 10)
                .fill(Palette.serverGradient)
                .frame(width: 40, height: 40)
                .overlay {
                    Image(systemName: "server.rack")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(.white)
                }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(profile.shownServerName)
                        .font(.system(size: 14, weight: isActive ? .bold : .semibold))
                        .lineLimit(1)
                    if isActive { ActiveBadge() }
                }
                Text("\(profile.username) • \(profile.displayURL)")
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.secondaryText)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if isSwitching {
                ProgressView().controlSize(.small).frame(width: 24, height: 24)
            } else {
                Menu {
                    if !isActive {
                        Button("Connect to Server", systemImage: "arrow.left.arrow.right", action: onTap)
                    }
                    Button("Edit Server", systemImage: "gearshape", action: onEdit)
                    Button("Rename Profile", systemImage: "character.cursor.ibeam", action: onRename)
                    Button("Remove", systemImage: "minus.circle", role: .destructive, action: onRemove)
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .menuStyle(.button)
                .buttonStyle(.borderless)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("More for \(profile.shownServerName)")
            }
        }
        .padding(12)
        .background(isActive ? Color(light: 0xFFFFFF, dark: 0x282828) : Color(light: 0xF9FAFB, dark: 0x121212), in: .rect(cornerRadius: 14))
        .overlay {
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(isActive ? Palette.accent.opacity(0.6) : Palette.hairline, lineWidth: isActive ? 1.5 : 1)
        }
        .contentShape(.rect(cornerRadius: 14))
        .onTapGesture { if !isSwitching { onTap() } }
    }
}

/// The green "ACTIVE" tag.
private struct ActiveBadge: View {
    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(Palette.green).frame(width: 6, height: 6)
            Text("ACTIVE")
                .font(.system(size: 9, weight: .bold))
                .tracking(0.4)
                .foregroundStyle(Palette.green)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(Palette.green.opacity(0.15), in: .rect(cornerRadius: 6))
    }
}
