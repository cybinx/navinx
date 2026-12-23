import Foundation
import ImportKit
import Observation
import SubsonicKit

/// Check Again by itself (N84, D352; in AppCore since the merge into `mac-app`, so the Mac runs it too), for every part of an import the Missing Music list remembers:
/// imported playlists, liked songs, albums and artists. `MainTabView` (and the Mac's shell) asks for a run when the saved
/// library is there (launch, sign-in, each finished library sync) and on a return to the foreground or
/// the network (`stampOnly`: it then asks the server, at most once a minute, whether its library
/// changed, and runs only if it did). What it may write and when it searches are `MissingAutoCheck`'s
/// rules (ImportKit); this runs them with the app's account, saved library and server.
///
/// Cheap by design: nothing at all for an empty list; one small request (`getScanStatus`) to learn of a
/// change; the saved library matched with no request; server searches only after the server's library
/// changed, at most `MissingAutoCheck.searchLimit` a run; one run at a time; nothing offline; every
/// request through the account's own client (the same transport, HTTP/3 and knock, as the rest, N82).
/// No alert and no toast: the Missing Music page shows a quiet line.
@Observable
public final class MissingAutoChecker {
    public private(set) var isRunning = false

    @ObservationIgnored private let defaults: UserDefaults
    /// A request that came while a run went: made once that run ends (two at once never run).
    @ObservationIgnored private var asked: (() -> Void)?

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    // MARK: The saved state, per account

    nonisolated static func key(account: String) -> String { "missingAutoCheck.\(account)" }

    static func state(account: String, defaults: UserDefaults = .standard) -> MissingAutoCheck.State {
        guard let data = defaults.data(forKey: key(account: account)),
              let state = try? JSONDecoder().decode(MissingAutoCheck.State.self, from: data) else { return .init() }
        return state
    }

    static func save(_ state: MissingAutoCheck.State, account: String, defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(state) { defaults.set(data, forKey: key(account: account)) }
    }

    /// Remove All: what was found by itself is no longer counted (the rest is kept, so no new pass of
    /// searches starts for a library already searched).
    public static func clearFound(account: String, defaults: UserDefaults = .standard) {
        var state = state(account: account, defaults: defaults)
        state.added = 0
        state.addedSince = nil
        save(state, account: account, defaults: defaults)
    }

    /// The Missing Music page's quiet line: what was found by itself, and since when.
    public static func note(account: String?, defaults: UserDefaults = .standard) -> String {
        guard let account else { return foundNothingNote }
        let state = state(account: account, defaults: defaults)
        guard state.added > 0, let since = state.addedSince else { return foundNothingNote }
        let day = since.formatted(.dateTime.month(.abbreviated).day())
        return "Found \(state.added) since \(day) and added \(state.added == 1 ? "it" : "them") by itself."
    }

    public static let foundNothingNote = "Checks again by itself when your server's music changes."

    // MARK: A run

    /// A run, if one may go now: signed in and online, not running already, the saved library there,
    /// something on the list. `stampOnly`: run only if the server's library changed (a foreground
    /// return); otherwise also when the saved library synced since the last run.
    public func request(account: AccountModel, library: LibraryModel, stampOnly: Bool = false) {
        if isRunning {
            asked = { [weak self] in self?.request(account: account, library: library, stampOnly: stampOnly) }
            return
        }
        guard let client = account.client, !account.isOffline,
              let mark = account.active?.accountKey.mark,
              !library.allSongs.isEmpty, !library.isFillingSongs else { return }
        let list = MissingMusicModel.store.load(account: mark)
        guard !list.isEmpty else { return }
        isRunning = true
        Task {
            await run(list: list, client: client, mark: mark, account: account, library: library, stampOnly: stampOnly)
            isRunning = false
            if let again = asked {
                asked = nil
                again()
            }
        }
    }

    private func run(list: MissingList, client: SubsonicClient, mark: String, account: AccountModel, library: LibraryModel, stampOnly: Bool) async {
        let now = Date.now
        var state = Self.state(account: mark, defaults: defaults)
        var stamp: String?
        if MissingAutoCheck.asksStamp(state, list: list, now: now) {
            stamp = (try? await client.scanStatus())?.libraryStamp
            state.stampChecked = now
        }
        let synced = library.lastSynced
        let plan = MissingAutoCheck.plan(state, list: list, stamp: stamp, librarySynced: stampOnly ? state.librarySynced : synced)
        state = plan.state
        guard plan.runs else {
            Self.save(state, account: mark, defaults: defaults)
            return
        }
        let index = await ImportCatalog.index(songs: library.allSongs, albums: library.allAlbums, artists: library.artists)
        let found = await MissingAutoCheck.arrivals(
            of: list, savedLibrary: index,
            search: plan.searches ? ImportServerLink(client: client) : nil,
            cursor: state.cursor
        )
        if plan.searches {
            state.cursor = found.next
            state.searchesLeft = !found.finished
        }
        if !stampOnly { state.librarySynced = synced }

        // Still this account, online, and no write a person started under way; the list as it is now.
        guard account.active?.accountKey.mark == mark, let client = account.client, !account.isOffline,
              MissingMusicModel.writesUnderWay == 0 else {
            Self.save(state, account: mark, defaults: defaults)
            return
        }
        let current = MissingMusicModel.store.load(account: mark)
        let outcome = MissingAutoCheck.outcome(of: current, arrivals: found.arrivals)
        var added = 0
        if outcome.writes.isEmpty {
            // Arrivals for a part that waits are kept as found (as the manual Check Again's Done does).
            if outcome.list != current {
                try? MissingMusicModel.store.save(outcome.list, account: mark)
                MissingMusicModel.announce(account: mark)
            }
        } else {
            var written = outcome.list
            let playlists = outcome.writes.compactMap { write -> String? in
                if case .insert(_, let id, _) = write { id } else { nil }
            }
            let likes = outcome.writes.contains { if case .favouriteSongs = $0 { true } else { false } }
            let done = await ImportWriting.run(&written, writer: ImportServerLink(client: client))
            try? MissingMusicModel.store.save(written, account: mark)
            added = MissingAutoCheck.addedCount(done)
            MissingMusicModel.announce(account: mark, playlists: playlists, liked: likes)
            await library.refreshPlaylists()
        }
        state.record(added: added, at: .now)
        Self.save(state, account: mark, defaults: defaults)
    }
}
