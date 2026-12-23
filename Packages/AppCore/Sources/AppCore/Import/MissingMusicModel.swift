import Foundation
import ImportKit
import Observation
import SubsonicKit

/// The signed-in account's Missing Music list (C75, D255): what an import couldn't find, kept on this
/// phone only, in a file per account in Application Support (`MissingListStore`). Each page that shows
/// it loads its own; every change is saved at once.
///
/// N84 (D352): Check Again also runs by itself (`MissingAutoChecker`), so a page's copy can be older than
/// the file. A change is made on the file's list as it is now (never on an older copy), and every change
/// is announced (`changed`), so the pages that show the list load it again.
@Observable
public final class MissingMusicModel {
    public init() {}

    public nonisolated static let store = MissingListStore(
        directory: AppFolders.applicationSupport.appending(path: "Import", directoryHint: .isDirectory)
    )

    /// Posted after the list changed on disk; `object` the account's mark, `userInfo["playlists"]` the
    /// server playlists the change wrote into (Check Again by itself), and `userInfo["liked"]` true when it
    /// liked songs.
    public nonisolated static let changed = Notification.Name("navinx.missingMusicChanged")

    /// Writes from the list to the server that a person started (Check Again's sheet, a grey row's add, a
    /// liked song's like): Check Again by itself doesn't write while one is under way.
    public static var writesUnderWay = 0

    public private(set) var list = MissingList()
    /// Whose list it is (`AccountKey.mark`): the profile's ID and a hash of its login.
    public private(set) var account: String?

    public func load(account: String?) {
        self.account = account
        list = account.map(Self.store.load) ?? MissingList()
    }

    /// The list as saved now (after a change made elsewhere).
    public func reload() {
        load(account: account)
    }

    /// Changes the list as saved now and saves it.
    public func update(_ change: (inout MissingList) -> Void) {
        if let account { list = Self.store.load(account: account) }
        change(&list)
        guard let account else { return }
        try? Self.store.save(list, account: account)
        Self.announce(account: account)
    }

    public func add(_ groups: [MissingGroup]) {
        update { $0.add(groups) }
    }

    public static func announce(account: String, playlists: [String] = [], liked: Bool = false) {
        NotificationCenter.default.post(name: changed, object: account, userInfo: ["playlists": playlists, "liked": liked])
    }

    /// Whether a notice is for this account.
    public static func isFor(_ notice: Notification, account: String?) -> Bool {
        account != nil && notice.object as? String == account
    }
}
