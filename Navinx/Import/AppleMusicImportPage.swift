import AppCore
import ImportKit
import MusicKit
import SwiftUI
import UIKit

/// Apple Music's way in (C75): the permission, then the reading, then what was read
/// (`ImportResultPage`). Denied: a line and a way to Settings. Not in the Flutter app.
struct AppleMusicImportPage: View {
    private enum Phase: Equatable { case ready, reading, empty, failed }

    @Environment(\.openLibraryRoute) private var openRoute
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var status = MusicAuthorization.currentStatus
    @State private var phase = Phase.ready

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                // The page's own title, so it moves with the page in a push and a pop (C66).
                PageTitle("Apple Music")
                VStack(spacing: 20) {
                    Image(systemName: "music.note")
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
        .ownPageTitle("Apple Music")
        // Back from Settings with the permission changed.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { status = MusicAuthorization.currentStatus }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch (status, phase) {
        case (.denied, _):
            message("Navinx isn't allowed to read your Apple Music library. You can allow it in Settings.")
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .accessibilityIdentifier("appleMusicOpenSettings")
        case (.restricted, _):
            message("Apple Music can't be read on this iPhone: access to it is restricted.")
        case (_, .reading):
            ProgressView().controlSize(.large).tint(Palette.accent)
            message("Reading your Apple Music library…")
        case (_, .empty):
            message("Your Apple Music library is empty.")
            readButton("Read Again")
        case (_, .failed):
            message("Couldn't read your Apple Music library. Check that the Music app is on this iPhone, then try again.")
            readButton("Try Again")
        default:
            message("Navinx reads the playlists, songs, albums and artists in your Apple Music library on this iPhone. Nothing is sent anywhere.")
            readButton("Read My Library")
        }
    }

    private func message(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 15))
            .foregroundStyle(Palette.secondaryText)
            .multilineTextAlignment(.center)
            .accessibilityIdentifier("appleMusicMessage")
    }

    private func readButton(_ title: String) -> some View {
        Button(title) { Task { await read() } }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .accessibilityIdentifier("appleMusicRead")
    }

    private func read() async {
        if status == .notDetermined {
            status = await MusicAuthorization.request()
        }
        guard status == .authorized else { return }
        phase = .reading
        do {
            let library = try await AppleMusicReader.read()
            if library.isEmpty {
                phase = .empty
            } else {
                phase = .ready
                openRoute(.importResult(library))
            }
        } catch {
            phase = .failed
        }
    }
}
