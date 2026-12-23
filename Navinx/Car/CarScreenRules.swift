import SharedKit

/// The car's screens' rules that need no car (C71 part C): what fits, how deep, which marks a row gets,
/// what the root shows in each state. Plain values only, so they are unit-tested; `CarScreens` draws them
/// with Apple's templates.
nonisolated enum CarScreenRules {
    /// Apple's CarPlay guide (not the SDK's headers): an audio app stacks at most 5 screens, the root included.
    static let deepestStack = 5

    // MARK: - Fitting the car

    /// The tabs the car can take: the first `maximum` (`CPTabBarTemplate.maximumTabCount`; past it the
    /// system throws).
    static func tabs(_ tabs: [CarTab], maximum: Int) -> [CarTab] {
        Array(tabs.prefix(max(maximum, 0)))
    }

    /// The limits of a screen at `stackCount` in the stack (1: the root).
    static func limits(items: Int, sections: Int, stackCount: Int) -> CarLimits {
        CarLimits(items: max(items, 0), sections: max(sections, 0),
                  screensLeft: max(deepestStack - max(stackCount, 1), 0))
    }

    /// The limits of a screen pushed from one with `parent`'s limits onto a stack of `stackCount`, or nil
    /// when no screen may be pushed: `parent.deeper`, never more than the stack itself has room for.
    static func limitsForPush(from parent: CarLimits, stackCount: Int) -> CarLimits? {
        guard parent.screensLeft > 0, stackCount < deepestStack else { return nil }
        var limits = parent.deeper
        limits.screensLeft = min(limits.screensLeft, max(deepestStack - (stackCount + 1), 0))
        return limits
    }

    /// The page cut to the car's limits (the content cuts it too; this keeps the car from trimming on its
    /// own): the first sections and the first rows across them; sections left with no row dropped.
    static func cut(_ page: CarPage, to limits: CarLimits) -> CarPage {
        var page = page
        var left = max(limits.items, 0)
        page.sections = page.sections.prefix(max(limits.sections, 0)).compactMap { section in
            var section = section
            section.rows = Array(section.rows.prefix(left))
            left -= section.rows.count
            return section.rows.isEmpty ? nil : section
        }
        return page
    }

    /// The page's line when it has no row: its own text, else nothing.
    static func emptyLine(of page: CarPage) -> String? {
        page.sections.allSatisfy(\.rows.isEmpty) ? page.emptyText : nil
    }

    // MARK: - Changes

    /// Whether a page on screen is asked for again. A new song only moves the marks on the rows already
    /// there (N109): asking again for every page cost the server a request each, at every song. Up Next
    /// starts from the playing song, so it is; Liked Songs is when the playing song's heart changed
    /// (`songMoved` false). A page that shows no row (`shown`: it failed, or came back empty) tries again
    /// with each song, so it recovers by itself; one still on its way (nil) is left to arrive.
    static func refills(_ destination: CarDestination, on change: CarChange, songMoved: Bool, shown: CarPage? = nil) -> Bool {
        switch change {
        case .state, .library: true
        case .queue: destination == .queue
        case .song: destination == .queue || (destination == .favorites && !songMoved) || shown?.hasRows == false
        }
    }

    /// Whether `page` may take the place of what is on screen: not a failure in the place of rows (N109).
    static func replaces(_ shown: CarPage?, with page: CarPage) -> Bool {
        guard page.isFailure, let shown else { return true }
        return !shown.hasRows
    }

    /// Whether a row has the playing mark now: a song's by what plays, any other as the content made it.
    static func isPlaying(_ row: CarRow, currentSongID: String?) -> Bool {
        row.songID.map { $0 == currentSongID } ?? row.isCurrentSong
    }

    // MARK: - A row

    struct RowMarks: Hashable {
        /// The disclosure mark: the row opens a screen.
        var disclosure: Bool
        /// The playing mark.
        var playing: Bool
        /// False only for a row that would open a screen with none left (the content should have made it play).
        var enabled: Bool
    }

    static func marks(for row: CarRow, screensLeft: Int) -> RowMarks {
        let opens = if case .open = row.action { true } else { false }
        let canOpen = screensLeft > 0
        return RowMarks(disclosure: opens && canOpen, playing: row.isCurrentSong, enabled: !opens || canOpen)
    }

    // MARK: - The root

    /// What the root shows.
    enum Root: Hashable {
        /// The content's tabs.
        case tabs
        /// One line and nothing to tap; `spinner` while the app is still on its way.
        case line(String, spinner: Bool)
    }

    static func root(for state: CarState) -> Root {
        switch state {
        case .ready: .tabs
        case .connecting: .line(connectingLine, spinner: true)
        // The widgets' text: a car can't sign in or approve a device.
        case .signedOut: .line("Open Navinx to sign in", spinner: false)
        case .locked: .line(IntentAnswer.locked.message, spinner: false)
        case .unreachable: .line(IntentAnswer.unreachable.message, spinner: false)
        }
    }

    /// New to the owner (C71): the app shows only a spinner while it signs in.
    static let connectingLine = "Connecting…"

    // MARK: - Texts

    /// Now Playing's button to the queue (new to the owner, C71).
    static let upNextTitle = "Up Next"
    /// The alert's one button (new to the owner, C71).
    static let alertButton = "OK"
}
