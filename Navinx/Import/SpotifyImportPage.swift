import AuthenticationServices
import ImportKit
import Observation
import SwiftUI
import UIKit

extension SpotifyImportRoute {
    @ViewBuilder
    var page: some View {
        switch self {
        case .ownKey: OwnSpotifyKeyPage()
        case .read(let clientID, let isServerKey): SpotifyImportPage(clientID: clientID, isServerKey: isServerKey)
        }
    }
}

/// The sign-in and the reading of a Spotify library (D258, D259): Spotify's own consent page in the
/// system's sign-in sheet when this phone isn't connected yet, then "Reading your Spotify library…" with
/// a running count and Cancel, then what was read (`ImportResultPage`). Each way it can stop says why in
/// the owner's words. Not in the Flutter app.
struct SpotifyImportPage: View {
    let clientID: String
    let isServerKey: Bool

    @Environment(AccountModel.self) private var account
    @Environment(\.openLibraryRoute) private var openRoute
    @Environment(\.webAuthenticationSession) private var webAuthentication
    @Environment(\.dismiss) private var dismiss
    @State private var model = SpotifyImportModel()
    /// Set once the page is in a window: the sign-in sheet needs one to show over.
    @State private var isInWindow = false

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                // The page's own title, so it moves with the page in a push and a pop (C66).
                PageTitle("Spotify")
                VStack(spacing: 20) {
                    Image(systemName: "music.note.list")
                        .font(.system(size: 56))
                        .foregroundStyle(.gray)
                        .accessibilityHidden(true)
                    content
                }
                .padding(.horizontal, 32)
                .padding(.top, 60)
            }
        }
        .background(Palette.background)
        .background(WindowArrival { isInWindow = true })
        .ownPageTitle("Spotify")
        // Started again once the page is in a window: `.task` keeps the page as it was first drawn, and
        // the sign-in action read then has no window to show over ("Cannot start
        // ASWebAuthenticationSession without providing presentation context"); the page drawn after the
        // window came gives one that does. With no window after a few seconds, it starts anyway (and the
        // sign-in's own failure says why).
        .task(id: isInWindow) {
            guard model.phase == .idle else { return }
            #if DEBUG
            if let phase = SpotifyKeyCheck.standInFailure {
                model.show(phase)
                return
            }
            #endif
            if case .wait(let time) = SpotifySignInWait.next(inWindow: isInWindow) {
                try? await Task.sleep(for: time)
                if Task.isCancelled { return }
            }
            start(fresh: false)
        }
        // Left with the back button or a swipe while reading: nothing read is kept.
        .onDisappear { if model.phase == .reading { model.cancel() } }
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .idle, .signingIn:
            ProgressView().controlSize(.large).tint(Palette.accent)
        case .reading:
            ProgressView().controlSize(.large).tint(Palette.accent)
            message("Reading your Spotify library…")
            Text("\(model.count) found so far")
                .font(.system(size: 15))
                .monospacedDigit()
                .foregroundStyle(Palette.secondaryText)
                .accessibilityIdentifier("spotifyCount")
            button("Cancel", prominent: false) {
                model.cancel()
                dismiss()
            }
        case .done:
            button("Read Again") { start(fresh: false) }
        case .empty:
            message("Your Spotify library is empty.")
            button("Read Again") { start(fresh: false) }
        case .failed(.keyRefused):
            message(isServerKey
                    ? "This server's Spotify key isn't working. Ask your server's admin to update it."
                    : "Spotify didn't accept this key. Check the Client ID and the redirect address of your app on Spotify's Dashboard.")
        case .failed(.accountRefused):
            message("Spotify refused this account. The owner of the Spotify key has to add your Spotify email under the key's User Management.")
            button("Try Again") { start(fresh: true) }
        case .failed(.signInLapsed):
            message("Spotify needs you to sign in again.")
            button("Reconnect Spotify") { start(fresh: true) }
        case .failed(.failed):
            message("Couldn't read your Spotify library. Try again.")
            button("Try Again") { start(fresh: false) }
        }
    }

    private func start(fresh: Bool) {
        model.start(
            clientID: clientID, profile: account.active, fresh: fresh,
            authenticate: { signIn in
                do {
                    return try await webAuthentication.authenticate(
                        using: signIn.address, callback: .customScheme(SpotifySignIn.callbackScheme),
                        preferredBrowserSession: nil, additionalHeaderFields: [:]
                    )
                } catch ASWebAuthenticationSessionError.canceledLogin {
                    return nil
                }
            },
            onRead: { library in openRoute(.importResult(library)) },
            onCancel: { dismiss() }
        )
    }

    private func message(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 15))
            .foregroundStyle(Palette.secondaryText)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("spotifyMessage")
    }

    @ViewBuilder
    private func button(_ title: String, prominent: Bool = true, action: @escaping () -> Void) -> some View {
        if prominent {
            Button(title, action: action)
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .accessibilityIdentifier("spotifyAction")
        } else {
            Button(title, action: action)
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .accessibilityIdentifier("spotifyCancel")
        }
    }
}

/// When the reading page starts the sign-in: at once in a window; with none yet, after `cap` (unless
/// the window comes first and starts it).
enum SpotifySignInWait {
    enum Step: Equatable {
        case start
        case wait(Duration)
    }

    static let cap = Duration.seconds(3)

    static func next(inWindow: Bool) -> Step {
        inWindow ? .start : .wait(cap)
    }
}

/// Calls `arrived` when its view is put in a window.
private struct WindowArrival: UIViewRepresentable {
    let arrived: () -> Void

    func makeUIView(context: Context) -> Probe {
        let probe = Probe()
        probe.arrived = arrived
        probe.isUserInteractionEnabled = false
        return probe
    }

    func updateUIView(_ probe: Probe, context: Context) {
        probe.arrived = arrived
    }

    final class Probe: UIView {
        var arrived: (() -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil, let arrived else { return }
            // Not while UIKit is moving views: SwiftUI's state is set on the next turn.
            DispatchQueue.main.async { arrived() }
        }
    }
}

/// The sign-in and the reading, off the view: the access token in memory only, the refresh token kept
/// (`SpotifyLinkStore`) as Spotify gives it. Cancel drops everything read.
@Observable
final class SpotifyImportModel {
    enum Phase: Equatable {
        case idle, signingIn, reading, done, empty
        case failed(SpotifyFailure)
    }

    private(set) var phase = Phase.idle
    private(set) var count = 0
    @ObservationIgnored private var task: Task<Void, Never>?

    /// Signs in when nothing is kept for this server and key (or `fresh`), then reads. `authenticate`
    /// shows the sign-in sheet and gives back Spotify's redirect, nil when the person closed it.
    func start(
        clientID: String, profile: ServerProfile?, fresh: Bool,
        authenticate: @escaping @MainActor (SpotifySignIn) async throws -> URL?,
        onRead: @escaping @MainActor (ImportedLibrary) -> Void,
        onCancel: @escaping @MainActor () -> Void
    ) {
        task?.cancel()
        count = 0
        guard let profile else {
            phase = .failed(.failed)
            return
        }
        let store = SpotifyLinkStore()
        if fresh { store.remove(profile.id) }
        let kept = store.refreshToken(for: profile, clientID: clientID)
        let network = SpotifyNetwork()
        let access = SpotifyAccess(clientID: clientID, refreshToken: kept, transport: network) { token in
            Task { @MainActor in store.keep(token, for: profile, clientID: clientID) }
        }
        phase = kept == nil ? .signingIn : .reading
        task = Task {
            do {
                if kept == nil {
                    let signIn = SpotifySignIn(clientID: clientID)
                    guard let callback = try await authenticate(signIn) else {
                        phase = .idle
                        onCancel()
                        return
                    }
                    switch signIn.callback(callback) {
                    case .code(let code): try await access.signIn(signIn, code: code)
                    case .cancelled:
                        phase = .idle
                        onCancel()
                        return
                    case .accountRefused: throw SpotifyFailure.accountRefused
                    case .keyRefused: throw SpotifyFailure.keyRefused
                    case .failed: throw SpotifyFailure.failed
                    }
                }
                phase = .reading
                let library = try await SpotifyAccountReader(access: access, transport: network).read { found in
                    Task { @MainActor [weak self] in self?.count = found }
                }
                try Task.checkCancellation()
                if library.isEmpty, library.unreadPlaylists.isEmpty, library.playlistsFailed == 0 {
                    phase = .empty
                } else {
                    phase = .done
                    onRead(library)
                }
            } catch is CancellationError {
                phase = .idle
            } catch let failure as SpotifyFailure {
                // A key or an account Spotify refuses, or a sign-in it no longer takes: nothing kept.
                if failure != .failed { store.remove(profile.id) }
                phase = .failed(failure)
            } catch {
                phase = .failed(.failed)
            }
        }
    }

    /// Stops at once; what was read is dropped.
    func cancel() {
        task?.cancel()
        task = nil
        phase = .idle
        count = 0
    }

    #if DEBUG
    func show(_ phase: Phase) {
        self.phase = phase
        if phase == .reading { count = 128 }
    }
    #endif
}
