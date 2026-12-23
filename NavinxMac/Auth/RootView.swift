import AppCore
import PlaybackKit
import SharedKit
import SubsonicKit
import SwiftUI

/// The iPhone's `RootView` (`Navinx/Auth/RootView.swift`) on the Mac: one screen per connection state (loading,
/// sign-in, connecting, unreachable, the app), device approval over everything, the toasts, and the same
/// hand-over of the connection to the player and downloads.
struct RootView: View {
    @Environment(AccountModel.self) private var account
    @Environment(ToastCenter.self) private var toasts
    @Environment(PlayerModel.self) private var player
    @Environment(DownloadModel.self) private var downloads
    @Environment(SmartDownloads.self) private var smartDownloads
    @Environment(AppNavigator.self) private var navigator
    @Environment(\.scenePhase) private var scenePhase
    @State private var wasInBackground = false

    private enum Screen { case loading, login, connecting, unreachable, app }

    private var screen: Screen {
        switch account.state {
        case .unknown: .loading
        case .authenticated, .offlineMode: .app
        case .serverUnreachable: .unreachable
        case .authenticating: account.active == nil ? .login : .connecting
        case .unauthenticated, .error: .login
        }
    }

    private var connection: PlaybackConnection { PlaybackConnection(account) }

    var body: some View {
        ZStack {
            switch screen {
            case .loading: LoadingView()
            case .login: LoginView()
            case .connecting: ConnectingView()
            case .unreachable: ServerUnreachableView()
            case .app:
                VStack(spacing: 0) {
                    if account.isOffline { OfflineBanner() }
                    // Made again for another account, also one Edit Server put under the same profile.
                    MainWindow().id(account.active?.accountKey)
                }
            }
            // A server that approves each device and hasn't approved this one (C45): over everything.
            if let flow = account.approval {
                DeviceApprovalView(flow: flow)
                    .transition(.opacity)
            }
        }
        .animation(.snappy, value: account.approval?.id)
        .overlay(alignment: .bottom) {
            // The app's window shows its own, above the player bar (`MainWindow`).
            if screen != .app, let toast = toasts.current {
                ToastView(toast: toast)
                    .frame(maxWidth: 480)
                    .padding(.bottom, 24)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.snappy, value: toasts.current)
        .task { await account.start() }
        .onChange(of: connection, initial: true) { old, new in
            PlaybackConnection.apply(
                from: old, to: new, windowless: false, account: account, player: player, downloads: downloads
            )
        }
        // A `navinx://` link (C39): only pages open; signed out, it's dropped.
        .onOpenURL { url in
            guard account.storedProfileID != nil, let destination = NavinxLink.destination(from: url) else { return }
            navigator.open(destination)
        }
        .alert(
            "Turn On Smart Downloads?",
            isPresented: Binding(get: { smartDownloads.question != nil }, set: { _ in }),
            presenting: smartDownloads.question
        ) { plan in
            Button("Not Now", role: .cancel) { smartDownloads.decline(plan) }
            Button("Turn On") { smartDownloads.turnOn(with: plan) }
        } message: { plan in
            Text(SmartDownloadWords.question(plan, server: account.active?.shownServerName))
        }
        .onChange(of: scenePhase) {
            if scenePhase != .active {
                player.saveNow()
                downloads.saveNow()
            }
            if scenePhase == .background { wasInBackground = true }
            // Back to the window: another device may have played meanwhile (C36).
            if scenePhase == .active, wasInBackground {
                wasInBackground = false
                player.checkServerQueue()
                smartDownloads.returnedToForeground()
            }
        }
    }
}

/// Before the saved login is read.
private struct LoadingView: View {
    var body: some View {
        ZStack {
            Palette.background
            ProgressView().controlSize(.large).tint(Palette.accent)
        }
    }
}

/// Checking the saved server; after 5 seconds it says it's slow, with offline mode where there are downloads.
private struct ConnectingView: View {
    @Environment(AccountModel.self) private var account
    @State private var isSlow = false

    var body: some View {
        ZStack {
            Palette.background
            VStack(spacing: 0) {
                ProgressView().controlSize(.large).tint(Palette.accent)
                if isSlow {
                    Text("The connection is taking a while...")
                        .font(.system(size: 14))
                        .foregroundStyle(.gray)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                        .padding(.top, 28)
                    if account.hasAnythingOffline {
                        Button("Open in offline mode", systemImage: "checkmark.circle") {
                            account.switchToOffline()
                        }
                        .buttonStyle(.borderedProminent)
                        .buttonBorderShape(.capsule)
                        .padding(.top, 20)
                    }
                }
            }
        }
        .task {
            try? await Task.sleep(for: .seconds(5))
            isSlow = true
        }
    }
}

/// The orange offline banner, above the window's content.
private struct OfflineBanner: View {
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "wifi.slash").font(.system(size: 13))
            Text("Offline Mode – Playing downloaded music only")
                .font(.system(size: 12, weight: .medium))
                .lineLimit(1)
        }
        .foregroundStyle(.white)
        .padding(.vertical, 6)
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity)
        .background(Color(hex: 0xFF9800))
        .accessibilityElement(children: .combine)
    }
}

/// The saved server didn't answer: Retry, Edit Server, Switch Server, offline mode, Disconnect (D58, D139).
private struct ServerUnreachableView: View {
    @Environment(AccountModel.self) private var account
    @State private var choosingServer = false
    @State private var editing: ServerProfile?

    var body: some View {
        VStack(spacing: 0) {
            Image(systemName: "wifi.slash")
                .font(.system(size: 60))
                .foregroundStyle(.gray)
            Text("Cannot reach server")
                .font(.system(size: 18, weight: .semibold))
                .multilineTextAlignment(.center)
                .padding(.top, 20)
            Text("Check your connection or server settings.")
                .foregroundStyle(.gray)
                .multilineTextAlignment(.center)
                .padding(.top, 6)

            VStack(spacing: 10) {
                Button {
                    Task { await account.retry() }
                } label: {
                    Label("Retry", systemImage: "arrow.clockwise").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)

                if let active = account.active {
                    Button {
                        editing = active
                    } label: {
                        Label("Edit Server", systemImage: "square.and.pencil").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }

                if !account.otherProfiles.isEmpty {
                    Button {
                        choosingServer = true
                    } label: {
                        Label("Switch Server", systemImage: "arrow.left.arrow.right").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }

                if account.hasAnythingOffline {
                    Button {
                        account.switchToOffline()
                    } label: {
                        Label("Open in offline mode", systemImage: "checkmark.circle").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                }

                Button {
                    account.disconnect()
                } label: {
                    Label("Disconnect", systemImage: "rectangle.portrait.and.arrow.right").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
            .controlSize(.large)
            .buttonBorderShape(.capsule)
            .frame(maxWidth: 320)
            .padding(.top, 28)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.background)
        .sheet(isPresented: $choosingServer) {
            SwitchProfileSheet()
        }
        .sheet(item: $editing) { profile in
            EditServerSheet(profile: profile)
        }
    }
}

/// The unreachable screen's list of the other saved logins.
private struct SwitchProfileSheet: View {
    @Environment(AccountModel.self) private var account
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            Text("Switch Server")
                .font(.system(size: 16, weight: .bold))
                .padding(.top, 20)
                .padding(.bottom, 8)
            List(account.otherProfiles) { profile in
                Button {
                    dismiss()
                    Task { await account.switchTo(profile) }
                } label: {
                    HStack(spacing: 14) {
                        Image(systemName: "person").foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(profile.chipLabel)
                            Text(profile.serverURL)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(12)
        }
        .frame(minWidth: 360, minHeight: 300)
    }
}
