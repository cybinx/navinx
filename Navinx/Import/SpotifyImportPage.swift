import AppCore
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
/// plain words. Not in the Flutter app.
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
