import AppCore
import AppKit
import AuthenticationServices
import HubKit
import ImportKit
import MusicKit
import SwiftUI
import UniformTypeIdentifiers

// The import's pages on a Mac (M6): Mac copies of the iPhone's (`Navinx/Import/ImportMusicPage.swift`,
// `AppleMusicImportPage.swift`, `SpotifyImportPage.swift`, `OwnSpotifyKeyPage.swift`, `ImportResultPage.swift`)
// with their texts, order and states, "this Mac" for "this iPhone", as pages of the main window at a readable
// width. The flow after the reading is the iPhone's own (`ImportFlowView.swift`, shared), in a sheet.

/// The import's pages' column: the iPhone's cards at a readable width, the page's heading on top.
private struct ImportColumn<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                PageHeading(title)
                    .padding(.bottom, -16)
                content()
            }
            .frame(maxWidth: 640)
            .padding(.bottom, 40)
            .frame(maxWidth: .infinity)
        }
        .pageBackground()
        .navigationTitle(title)
    }
}

// MARK: - The ways in

/// Import Music (C75, D252, D254, D258, D259): Apple Music on this Mac, Spotify's account data or playlist files,
/// and a Spotify sign-in with the server's key or one of the person's own.
struct ImportMusicPage: View {
    @Environment(AccountModel.self) private var account
    @Environment(\.openLibraryRoute) private var openRoute
    #if DEBUG
    @Environment(LibraryModel.self) private var savedLibrary
    #endif

    @State private var missing = MissingMusicModel()
    @State private var flowItem: ImportFlowItem?
    @State private var isPicking = false
    @State private var isReading = false
    @State private var failure: ImportFileReader.Failure?
    /// The server's Spotify key, asked each time the page opens (nothing kept), and whether this Mac is signed in
    /// to Spotify with it.
    @State private var spotifyKey = SpotifyKeyState.checking
    @State private var isSpotifyConnected = false

    var body: some View {
        ImportColumn(title: "Import Music") {
            Text("Bring your playlists, liked songs, albums and artists from another app. They're read on this Mac, and nothing changes on your server until you confirm.")
                .importNote()
            SettingsSection(title: "APPLE MUSIC") {
                SettingsRow(title: "Apple Music", subtitle: "Your library on this Mac", action: { openRoute(.importAppleMusic) }) {
                    SettingsGlyph("music.note", colors: gradient(0xFA243C, 0xFF6482))
                } trailing: {
                    ImportChevron()
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                SettingsSection(title: "SPOTIFY") {
                    SettingsRow(title: "Spotify Data or Playlist Files", subtitle: "A ZIP, a folder, or JSON and CSV files", action: { isPicking = true }) {
                        SettingsGlyph("doc.zipper", colors: gradient(0x34C759, 0x30D158))
                    } trailing: {
                        ImportChevron()
                    }
                    SettingsRule()
                    spotifyRows
                }
                Text("Spotify emails your account data as a ZIP when you ask for it in your Spotify account's privacy settings.")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.secondaryText)
                    .padding(.horizontal, 32)
            }
            if !missing.list.isEmpty {
                SettingsSection(title: "MISSING MUSIC") {
                    SettingsRow(title: "Missing Music", subtitle: Self.missingSubtitle(missing.list), action: { openRoute(.missingMusic) }) {
                        SettingsGlyph("questionmark.circle", colors: gradient(0xFF9500, 0xFFB340))
                    } trailing: {
                        ImportChevron()
                    }
                }
            }
            #if DEBUG
            SettingsSection(title: "DEBUG") {
                SettingsRow(title: "Made-Up Library", subtitle: "Try the import with sample music", action: {
                    flowItem = ImportFlowItem(library: ImportSamples.library(from: savedLibrary))
                }) {
                    SettingsGlyph("hammer.fill", colors: gradient(0x8E8E93, 0xAEAEB2))
                }
            }
            #endif
        }
        .disabled(isReading)
        .overlay {
            if isReading {
                VStack(spacing: 16) {
                    ProgressView().controlSize(.large).tint(Palette.accent)
                    Text("Reading…").foregroundStyle(Palette.secondaryText)
                }
                .padding(24)
                .glassEffect(in: .rect(cornerRadius: 20))
            }
        }
        .fileImporter(
            isPresented: $isPicking,
            allowedContentTypes: [.zip, .folder, .json, .commaSeparatedText, .tabSeparatedText],
            allowsMultipleSelection: true
        ) { result in
            if case .success(let urls) = result, !urls.isEmpty { read(urls) }
        }
        .neutralAlert(
            LocalizedStringKey(failure.map(Self.failureTitle) ?? ""),
            isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failure.map(Self.failureMessage) ?? "")
        }
        .onAppear {
            missing.load(account: account.active?.accountKey.mark)
            refreshSpotifyConnection()
        }
        .task {
            if spotifyKey == .checking { await checkSpotifyKey() }
            #if DEBUG
            PartsCheck.pageShown(spotify: Self.keyNote(spotifyKey), missing: !missing.list.isEmpty)
            #endif
        }
        .importFlow($flowItem)
        .onChange(of: flowItem == nil) { _, closed in
            if closed { missing.load(account: account.active?.accountKey.mark) }
        }
    }

    /// The SPOTIFY section's sign-in rows (D259): the server's key when it has one (and only that), else a key of
    /// the person's own; a question the server didn't answer can be asked again.
    @ViewBuilder
    private var spotifyRows: some View {
        switch spotifyKey {
        case .checking:
            SettingsRow(title: "Spotify") {
                spotifyGlyph
            } trailing: {
                ProgressView().controlSize(.small)
            }
        case .server(let clientID):
            SettingsRow(
                title: "Spotify", subtitle: isSpotifyConnected ? "Connected" : "Sign in to read your library",
                action: { openRoute(.importSpotify(.read(clientID: clientID, isServerKey: true))) }
            ) {
                spotifyGlyph
            } trailing: {
                ImportChevron()
            }
            if isSpotifyConnected {
                SettingsRule()
                SettingsRow(title: "Disconnect Spotify", titleColor: Color(hex: 0xFF3B30), action: disconnectSpotify) {
                    SettingsGlyph("xmark", colors: gradient(0xFF3B30, 0xFF453A))
                }
            }
        case .none:
            SettingsRow(
                title: "Use Your Own Spotify Key", subtitle: "For Spotify developers: sign in with an app of your own",
                action: { openRoute(.importSpotify(.ownKey)) }
            ) {
                SettingsGlyph("key.fill", colors: gradient(0x8E8E93, 0xAEAEB2))
            } trailing: {
                ImportChevron()
            }
        case .unchecked:
            SettingsRow(title: "Couldn't check for a Spotify key", subtitle: "Try Again", action: {
                spotifyKey = .checking
                Task { await checkSpotifyKey() }
            }) {
                spotifyGlyph
            }
        }
    }

    private var spotifyGlyph: some View {
        SettingsGlyph("music.note.list", colors: gradient(0x1DB954, 0x1ED760))
    }

    private func checkSpotifyKey() async {
        let answer = await SpotifyKeyCheck.ask(client: account.client, profile: account.active?.id)
        guard !Task.isCancelled else { return }
        spotifyKey = answer
        refreshSpotifyConnection()
    }

    private func refreshSpotifyConnection() {
        guard case .server(let clientID) = spotifyKey else {
            isSpotifyConnected = false
            return
        }
        isSpotifyConnected = account.active.map { SpotifyLinkStore().isConnected($0, clientID: clientID) } ?? false
    }

    /// Ends this Mac's Spotify sign-in for this server. Spotify's own list of connected apps isn't touched.
    private func disconnectSpotify() {
        if let profile = account.active { SpotifyLinkStore().remove(profile.id) }
        isSpotifyConnected = false
    }

    /// Reads off the main thread, then shows what was found or why nothing was.
    private func read(_ urls: [URL]) {
        isReading = true
        Task {
            let outcome = await Task.detached(priority: .userInitiated) {
                Result { try ImportFileReader.read(urls) }
            }.value
            isReading = false
            switch outcome {
            case .success(let library):
                openRoute(.importResult(library))
            case .failure(let error):
                failure = error as? ImportFileReader.Failure ?? .unreadable
            }
        }
    }

    static func failureTitle(_ failure: ImportFileReader.Failure) -> String {
        switch failure {
        case .nothingFound: "Nothing to Import"
        case .damagedArchive, .unsupportedArchive: "Couldn't Open the ZIP"
        case .tooLarge: "Too Large to Read"
        case .unreadable: "Couldn't Read the Files"
        }
    }

    /// The iPhone's messages, Finder for its Files.
    static func failureMessage(_ failure: ImportFileReader.Failure) -> String {
        switch failure {
        case .nothingFound:
            "No playlists, songs, albums or artists were found in what you picked."
        case .damagedArchive:
            "It may be damaged or not fully downloaded. Download it again, or open it in Finder and pick the folder it makes."
        case .unsupportedArchive:
            "It's packed in a way Navinx can't read. Open it in Finder and pick the folder it makes."
        case .tooLarge:
            "What you picked is more than Navinx reads at once. Pick Spotify's ZIP by itself, or only the playlist files."
        case .unreadable:
            "Navinx couldn't open what you picked. Try picking it again."
        }
    }

    /// "68 songs and 2 albums not on your server yet" (here and in Settings › Servers).
    static func missingSubtitle(_ list: MissingList) -> String {
        let counts = MissingRows.counts(list)
        var things: [String] = []
        if counts.songs > 0 { things.append(SettingsFormat.songs(counts.songs).lowercased()) }
        if counts.albums > 0 { things.append(SettingsFormat.count(counts.albums, "album")) }
        if counts.artists > 0 { things.append(SettingsFormat.count(counts.artists, "artist")) }
        return things.isEmpty ? "Found, waiting to be written" : "\(ImportWords.join(things)) not on your server yet"
    }

    #if DEBUG
    static func keyNote(_ key: SpotifyKeyState) -> String {
        switch key {
        case .checking: "checking"
        case .server: "the server's"
        case .none: "none (own key)"
        case .unchecked: "unchecked"
        }
    }
    #endif
}

// MARK: - Apple Music

/// Apple Music's way in (C75): the permission, then the reading, then what was read (`ImportResultPage`). Denied:
/// a line and a way to System Settings' Media & Apple Music.
struct AppleMusicImportPage: View {
    private enum Phase: Equatable { case ready, reading, empty, failed }

    /// System Settings › Privacy & Security › Media & Apple Music.
    static let privacySettings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Media")!

    @Environment(\.openLibraryRoute) private var openRoute
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var status = MusicAuthorization.currentStatus
    @State private var phase = Phase.ready

    var body: some View {
        ImportColumn(title: "Apple Music") {
            VStack(spacing: 20) {
                Image(systemName: "music.note")
                    .font(.system(size: 52))
                    .foregroundStyle(.gray)
                    .accessibilityHidden(true)
                content
            }
            .frame(maxWidth: 440)
            .padding(.horizontal, 32)
            .padding(.top, 40)
        }
        // Back from System Settings with the permission changed.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { status = MusicAuthorization.currentStatus }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            status = MusicAuthorization.currentStatus
        }
        #if DEBUG
        .task { PartsCheck.note("apple music: permission \(String(describing: status))") }
        #endif
    }

    @ViewBuilder
    private var content: some View {
        switch (status, phase) {
        case (.denied, _):
            message("Navinx isn't allowed to read your Apple Music library. You can allow it in System Settings.")
            Button("Open System Settings") { openURL(Self.privacySettings) }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
        case (.restricted, _):
            message("Apple Music can't be read on this Mac: access to it is restricted.")
        case (_, .reading):
            ProgressView().controlSize(.large).tint(Palette.accent)
            message("Reading your Apple Music library…")
        case (_, .empty):
            message("Your Apple Music library is empty.")
            readButton("Read Again")
        case (_, .failed):
            message("Couldn't read your Apple Music library. Check that the Music app is on this Mac, then try again.")
            readButton("Try Again")
        default:
            message("Navinx reads the playlists, songs, albums and artists in your Apple Music library on this Mac. Nothing is sent anywhere.")
            readButton("Read My Library")
        }
    }

    private func message(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 14))
            .foregroundStyle(Palette.secondaryText)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func readButton(_ title: String) -> some View {
        Button(title) { Task { await read() } }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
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

// MARK: - Spotify

extension SpotifyImportRoute {
    @ViewBuilder
    var page: some View {
        switch self {
        case .ownKey: OwnSpotifyKeyPage()
        case .read(let clientID, let isServerKey): SpotifyImportPage(clientID: clientID, isServerKey: isServerKey)
        }
    }
}

/// The sign-in and the reading of a Spotify library (D258, D259): Spotify's own consent page in the system's
/// sign-in window when this Mac isn't connected yet, then "Reading your Spotify library…" with a running count and
/// Cancel, then what was read (`ImportResultPage`). A Mac's page is in its window from the start, so the sign-in
/// starts at once (the iPhone waits for its window).
struct SpotifyImportPage: View {
    let clientID: String
    let isServerKey: Bool

    @Environment(AccountModel.self) private var account
    @Environment(\.openLibraryRoute) private var openRoute
    @Environment(\.webAuthenticationSession) private var webAuthentication
    @Environment(\.closePage) private var closePage
    @State private var model = SpotifyImportModel()

    var body: some View {
        ImportColumn(title: "Spotify") {
            VStack(spacing: 20) {
                Image(systemName: "music.note.list")
                    .font(.system(size: 52))
                    .foregroundStyle(.gray)
                    .accessibilityHidden(true)
                content
            }
            .frame(maxWidth: 440)
            .padding(.horizontal, 32)
            .padding(.top, 40)
        }
        .task {
            guard model.phase == .idle else { return }
            start(fresh: false)
        }
        // Left with Back while reading: nothing read is kept.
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
                .font(.system(size: 14))
                .monospacedDigit()
                .foregroundStyle(Palette.secondaryText)
            button("Cancel", prominent: false) {
                model.cancel()
                closePage()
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
            onCancel: { closePage() }
        )
    }

    private func message(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 14))
            .foregroundStyle(Palette.secondaryText)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private func button(_ title: String, prominent: Bool = true, action: @escaping () -> Void) -> some View {
        if prominent {
            Button(title, action: action)
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .controlSize(.large)
        } else {
            Button(title, action: action)
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.large)
        }
    }
}

/// "Your Own Spotify Key" (D259), only for a server with no key of its own: the steps to make a Spotify app, its
/// Client ID pasted and kept on this Mac, then the sign-in. Navinx talks to Spotify from the Mac alone.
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
        ImportColumn(title: "Your Own Spotify Key") {
            SettingsSection(title: "STEPS") {
                step(1) {
                    Button("Open Spotify's Dashboard") { openURL(Self.dashboard) }
                        .buttonStyle(.link)
                }
                SettingsRule(indent: 16)
                step(2) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Create an app with Web API and this redirect address, then paste its Client ID.")
                            .fixedSize(horizontal: false, vertical: true)
                        HStack {
                            Text(SpotifySignIn.redirectURI)
                                .font(.system(size: 13, design: .monospaced))
                                .textSelection(.enabled)
                            Spacer()
                            Button("Copy") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(SpotifySignIn.redirectURI, forType: .string)
                            }
                        }
                        HStack {
                            TextField("Client ID", text: $clientID)
                                .font(.system(size: 13, design: .monospaced))
                                .textFieldStyle(.roundedBorder)
                                .autocorrectionDisabled()
                            PasteButton(payloadType: String.self) { strings in
                                guard let text = strings.first?.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
                                Task { @MainActor in clientID = text }
                            }
                            .labelStyle(.titleOnly)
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
                }
            }
            Text("Navinx talks to Spotify from this Mac only. Nothing is sent to your server.")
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
                }
            }
        }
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
                .font(.system(size: 14, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(Palette.secondaryText)
            content()
                .font(.system(size: 14))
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

// MARK: - What was read

/// What a reading found (C75, part B): the counts of each kind and the playlists' names, then Continue into the
/// flow (choose, match, the Missing step, the writes), in a sheet. Done there goes back to the import's page.
struct ImportResultPage: View {
    let library: ImportedLibrary
    @Environment(\.closePage) private var closePage
    @State private var flowItem: ImportFlowItem?

    /// The playlists shown by name: all but Apple Music's library songs, which are a kind of their own.
    private var shownPlaylists: [ImportedPlaylist] {
        library.playlists.filter { $0.role != .librarySongs }
    }

    var body: some View {
        ImportColumn(title: Self.title(library.source)) {
            SettingsSection(title: "FOUND") {
                let kinds = Self.kinds(library)
                ForEach(kinds, id: \.title) { kind in
                    SettingsRow(title: kind.title, subtitle: kind.subtitle) {
                        SettingsGlyph(kind.systemImage, colors: gradient(0x5856D6, 0x7B68EE))
                    } trailing: {
                        Text("\(kind.count)").monospacedDigit().fixedSize()
                    }
                    .accessibilityElement(children: .combine)
                    if kind.title != kinds.last?.title { SettingsRule() }
                }
            }
            if !shownPlaylists.isEmpty {
                SettingsSection(title: "PLAYLISTS") {
                    ForEach(Array(shownPlaylists.enumerated()), id: \.element.id) { index, playlist in
                        SettingsRow(title: playlist.name, subtitle: Self.playlistSubtitle(playlist)) {
                            EmptyView()
                        }
                        .accessibilityElement(children: .combine)
                        if index < shownPlaylists.count - 1 { SettingsRule(indent: 16) }
                    }
                }
            }
            if !library.unreadPlaylists.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    SettingsSection(title: "NOT READ") {
                        ForEach(Array(library.unreadPlaylists.enumerated()), id: \.offset) { index, name in
                            SettingsRow(title: name) {
                                EmptyView()
                            }
                            if index < library.unreadPlaylists.count - 1 { SettingsRule(indent: 16) }
                        }
                    }
                    Text(Self.followedNote)
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.secondaryText)
                        .padding(.horizontal, 32)
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                if library.playlistsFailed > 0 {
                    Text(Self.failedNote(library.playlistsFailed))
                }
                if library.unreadItems > 0 {
                    Text(Self.unreadNote(library.unreadItems))
                }
                Text("Nothing has been sent anywhere or changed on your server.")
            }
            .font(.system(size: 12))
            .foregroundStyle(Palette.secondaryText)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 32)
            .padding(.top, -12)
        }
        .safeAreaInset(edge: .bottom) {
            ImportBottomBar(title: "Continue", isEnabled: !library.isEmpty, note: nil, identifier: "importContinue") {
                flowItem = ImportFlowItem(library: library, onFinished: { closePage() })
            }
            .frame(maxWidth: 640)
        }
        .importFlow($flowItem)
        #if DEBUG
        .task { PartsCheck.resultShown(kinds: Self.kinds(library).map { "\($0.title) \($0.count)" }, flow: $flowItem) }
        #endif
    }

    /// "12 songs", or "12 songs, as liked songs" for a playlist that goes to favourites.
    static func playlistSubtitle(_ playlist: ImportedPlaylist) -> String {
        let songs = CountText.songs(playlist.songs.count)
        return playlist.role == .favourites ? "\(songs), as liked songs" : songs
    }

    /// Why the playlists under "NOT READ" weren't read (D259).
    static let followedNote = "Spotify doesn't let apps read playlists you follow but didn't make. Use Spotify Data or Playlist Files for these."

    static func failedNote(_ count: Int) -> String {
        count == 1
            ? "1 of your playlists couldn't be read. Try again later."
            : "\(count) of your playlists couldn't be read. Try again later."
    }

    static func unreadNote(_ count: Int) -> String {
        count == 1
            ? "1 item wasn't read as a song: a podcast episode, an audiobook, or a row with no title."
            : "\(count) items weren't read as songs: podcast episodes, audiobooks, or rows with no title."
    }

    static func title(_ source: ImportSource) -> String {
        switch source {
        case .appleMusic: "From Apple Music"
        case .spotifyDataDownload, .spotifyAccount: "From Spotify"
        case .playlistFile: "From Your Files"
        }
    }

    struct Kind {
        let title: String
        let subtitle: String?
        let systemImage: String
        let count: Int
    }

    /// The kinds that hold anything, in the plan's order.
    static func kinds(_ library: ImportedLibrary) -> [Kind] {
        let playlists = library.playlists.filter { $0.role == .playlist }
        let librarySongs = library.playlists.filter { $0.role == .librarySongs }.reduce(0) { $0 + $1.songs.count }
        return [
            Kind(title: "Playlists", subtitle: playlists.isEmpty ? nil : CountText.songs(playlists.reduce(0) { $0 + $1.songs.count }),
                 systemImage: "music.note.list", count: playlists.count),
            Kind(title: "Liked Songs", subtitle: nil, systemImage: "heart.fill", count: library.likedSongCountAtStart),
            Kind(title: "Albums", subtitle: nil, systemImage: "square.stack.fill", count: library.albums.count),
            Kind(title: "Artists", subtitle: nil, systemImage: "music.microphone", count: library.artists.count),
            Kind(title: "Library Songs", subtitle: "Other songs in your library", systemImage: "music.note", count: librarySongs),
        ].filter { $0.count > 0 }
    }
}

// MARK: - The offer

/// The import's offer after an account's first sign-in here (C75, D254): what the import does, and its two
/// answers. A Mac's sheet (the iPhone's is half the screen).
private struct ImportOfferSheet: View {
    let onImport: () -> Void
    let onNotNow: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            SettingsGlyph("square.and.arrow.down", colors: gradient(0x5856D6, 0x7B68EE))
                .scaleEffect(1.6)
                .padding(.top, 8)
                .padding(.bottom, 4)
            Text("Bring your music over")
                .font(.system(size: 20, weight: .bold))
                .multilineTextAlignment(.center)
            Text("Import your playlists, liked songs, albums and artists. Nothing on your server is changed until you confirm.")
                .font(.system(size: 14))
                .foregroundStyle(Palette.secondaryText)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 8) {
                Button(action: onImport) {
                    Text("Import Music…")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .tint(Palette.accent)
                .keyboardShortcut(.defaultAction)
                Button("Not now", action: onNotNow)
                    .controlSize(.large)
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.top, 8)
        }
        .padding(24)
        .frame(width: 400)
        .background(Palette.background)
    }
}

extension View {
    /// Shows the offer over the window for `account` (the signed-in one), while nothing else asks first. `open`
    /// opens the import's page once the sheet has gone.
    func importOfferSheet(_ offer: ImportOffer, account: String?, isBlocked: Bool, open: @escaping () -> Void) -> some View {
        modifier(ImportOfferPresenter(offer: offer, account: account, isBlocked: isBlocked, open: open))
    }
}

private struct ImportOfferPresenter: ViewModifier {
    let offer: ImportOffer
    let account: String?
    let isBlocked: Bool
    let open: () -> Void
    @State private var opens = false

    func body(content: Content) -> some View {
        content.sheet(
            isPresented: Binding(
                get: { offer.pending != nil && offer.pending == account && !isBlocked },
                set: { if !$0 { offer.answered() } }
            ),
            onDismiss: {
                if opens {
                    opens = false
                    open()
                }
            }
        ) {
            ImportOfferSheet(
                onImport: {
                    opens = true
                    offer.answered()
                },
                onNotNow: { offer.answered() }
            )
        }
    }
}
