import Foundation
import ImportKit
import Observation
import SubsonicKit

/// The quiet note after a library sync (C75, D255): "5 missing songs are on your server now", when the
/// Missing Music list's sure arrivals are above zero and not the number last said. Nothing is added: the
/// user opens Missing Music and checks again. The last number said is kept per account.
public enum MissingArrivalToast {
    public static let key = "import_missing_note_counts"

    /// The note's text, or nil when there's nothing new to say.
    public static func text(account: String, songs: [Song], albums: [Album], artists: [Artist]) async -> String? {
        let list = MissingMusicModel.store.load(account: account)
        let last = (UserDefaults.standard.dictionary(forKey: key) as? [String: Int])?[account]
        guard !list.isEmpty else {
            if last != nil { remember(nil, account: account) }
            return nil
        }
        let index = await ImportCatalog.index(songs: songs, albums: albums, artists: artists)
        let note = MissingArrivalNote(list, index: index)
        guard MissingArrivalNote.shouldShow(note.total, lastShown: last) else {
            if note.total == 0, last != nil { remember(nil, account: account) }
            return nil
        }
        remember(note.total, account: account)
        return note.text
    }

    private static func remember(_ count: Int?, account: String) {
        var counts = (UserDefaults.standard.dictionary(forKey: key) as? [String: Int]) ?? [:]
        counts[account] = count
        UserDefaults.standard.set(counts, forKey: key)
    }
}

/// The import's one-time offer (C75, D254): after an account's first sign-in on this phone, once, a
/// sheet over the app (never over the sign-in or the device approval's screens). "Not now" is
/// remembered for that account; the import stays in Settings → Servers. Not in the Flutter app.
@Observable
public final class ImportOffer {
    /// The account it's for (`AccountKey.login`: a hash of the address and username).
    public private(set) var pending: String?
    @ObservationIgnored private let memory = ImportOfferMemory()

    public init() {}

    /// From `AccountModel.onFirstSignIn`.
    public func signedInFirstTime(_ profile: ServerProfile) {
        let account = profile.accountKey.login
        guard memory.shouldOffer(account: account, isFirstSignIn: true, isSuppressed: Self.isSuppressed) else { return }
        pending = account
    }

    /// Answered either way (or swiped away): not offered again for this account.
    public func answered() {
        if let pending { memory.settle(pending) }
        pending = nil
    }

    /// The import was used for this account: no offer for it later.
    public static func used(by profile: ServerProfile?) {
        guard let profile else { return }
        ImportOfferMemory().settle(profile.accountKey.login)
    }

    #if DEBUG
    /// `-UITestImportOffer`: offered for the signed-in account at once, as after its first sign-in (C75's
    /// look on a clone of the signed-in simulator, which signs in to nothing new).
    public func offerIfAsked(account: String?) {
        guard let account, ProcessInfo.processInfo.arguments.contains("-UITestImportOffer") else { return }
        pending = account
    }
    #endif

    /// UI tests and the store's pictures sign in afresh: no offer unless the run asks for it
    /// (`-UITestImportOffer`). Release builds take no test arguments.
    private static var isSuppressed: Bool {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        return !arguments.contains("-UITestImportOffer") && arguments.contains { $0.hasPrefix("-UITest") }
        #else
        false
        #endif
    }
}
