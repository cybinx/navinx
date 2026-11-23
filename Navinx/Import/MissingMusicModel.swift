import Foundation
import ImportKit
import Observation
import SubsonicKit

/// The signed-in account's Missing Music list (C75, D255): what an import couldn't find, kept on this
/// phone only, in a file per account in Application Support (`MissingListStore`). Each page that shows
/// it loads its own; every change is saved at once.
@Observable
final class MissingMusicModel {
    nonisolated static let store = MissingListStore(
        directory: URL.applicationSupportDirectory.appending(path: "Import", directoryHint: .isDirectory)
    )

    private(set) var list = MissingList()
    /// Whose list it is (`AccountKey.mark`): the profile's ID and a hash of its login.
    private(set) var account: String?

    func load(account: String?) {
        self.account = account
        list = account.map(Self.store.load) ?? MissingList()
    }

    /// Changes the list and saves it.
    func update(_ change: (inout MissingList) -> Void) {
        change(&list)
        guard let account else { return }
        try? Self.store.save(list, account: account)
    }

    func add(_ groups: [MissingGroup]) {
        update { $0.add(groups) }
    }
}
