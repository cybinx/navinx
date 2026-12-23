import Foundation

/// What each account's server last took of its Missing Music list (N107, D404): only a digest and when, in
/// `UserDefaults`, per account (`AccountKey.mark`: the profile, its server and its username). The same list
/// isn't sent again, however often the app opens, until the server may be about to forget it.
public nonisolated struct MissingSent {
    struct Record: Equatable {
        let digest: String
        let at: Date
    }

    /// An unchanged list goes again after this long: a server may drop one it wasn't sent for 14 or 30 days.
    static let again: TimeInterval = 7 * 86_400
    /// The same when the server's tab shows no list at all, so it lost this one: at most daily, in case the
    /// server just doesn't show it.
    static let againWhenLost: TimeInterval = 86_400

    private static let prefix = "missing_sent_"
    let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func record(account: String) -> Record? {
        guard let saved = defaults.dictionary(forKey: Self.prefix + account),
              let digest = saved["digest"] as? String, let at = saved["at"] as? Double else { return nil }
        return Record(digest: digest, at: Date(timeIntervalSince1970: at))
    }

    /// Whether the list goes now. An empty one goes only to end one that was sent.
    func isDue(digest: String, isEmpty: Bool, account: String, isLost: Bool, now: Date) -> Bool {
        guard let last = record(account: account) else { return !isEmpty }
        guard last.digest == digest, !isEmpty else { return true }
        let age = now.timeIntervalSince(last.at)
        return age < 0 || age >= (isLost ? Self.againWhenLost : Self.again)
    }

    /// The server took the whole list; after an empty one there is nothing left to remember.
    func took(digest: String, isEmpty: Bool, account: String, now: Date) {
        if isEmpty {
            defaults.removeObject(forKey: Self.prefix + account)
        } else {
            defaults.set(["digest": digest, "at": now.timeIntervalSince1970], forKey: Self.prefix + account)
        }
    }

    /// A removed profile's records, whichever server and username it had.
    public func remove(profileID: UUID) {
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(Self.prefix + profileID.uuidString) {
            defaults.removeObject(forKey: key)
        }
    }
}
