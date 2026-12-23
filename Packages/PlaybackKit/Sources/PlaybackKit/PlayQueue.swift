import Foundation
import SubsonicKit

/// Flutter `RepeatMode`, in its order, which is also the order the repeat button cycles through.
public enum RepeatMode: Int, Sendable, CaseIterable {
    case off, all, one

    /// The repeat button's next mode (Flutter `toggleRepeat`).
    public var next: RepeatMode {
        switch self {
        case .off: .all
        case .all: .one
        case .one: .off
        }
    }
}

/// What's playing and what's up next. Pure, so it's tested without audio.
///
/// Works like Apple Music (D23): shuffling reorders the songs after the current one (N88: what has played
/// before it stays as it is, D364), the queue's order is always the playing order, and turning shuffle off
/// brings the original order back.
///
/// Auto DJ's songs (C21, D90) are "autoplay" places: always the last upcoming ones, after the user's
/// own, as Apple Music's Autoplay. A place stops being autoplay once it has been reached.
///
/// The user's queue (N88, D364, Spotify's): songs added with Add to Queue (to its end) or Play Next (to its
/// top) wait together as "queued" places, so they play next whatever list is playing (the "source"): current →
/// the queue → the rest of the source → Auto DJ's. A queued place that is reached leaves the queue and stays
/// where it played, as history: Previous goes back to it, and going forward from there replays what played
/// after it before the queue and the source carry on. It never starts the source over: Repeat All's wrap
/// and the queue's end drop the queued songs already played. Shuffle reorders only the source's songs still to
/// come and leaves the history alone; a new source keeps the queue.
public struct PlayQueue: Sendable, Equatable {
    /// One place in the queue. A song can be queued twice, so places have their own identity.
    struct Entry: Sendable, Equatable {
        let id: UUID
        var song: Song
        /// Added by Auto DJ and not yet reached.
        var isAutoplay: Bool
        /// Waiting in the user's queue (Add to Queue, Play Next; N88): not reached yet.
        var isQueued: Bool
        /// Came from the user's queue and has been reached (or passed over): history, never the source's.
        var wasQueued: Bool

        init(id: UUID = UUID(), song: Song, isAutoplay: Bool = false, isQueued: Bool = false) {
            self.id = id
            self.song = song
            self.isAutoplay = isAutoplay
            self.isQueued = isQueued
            wasQueued = false
        }
    }

    private var entries: [Entry] = []
    /// The order to return to when shuffle goes off; nil unless this queue has been shuffled.
    private var unshuffled: [Entry]?
    /// The position of the current song, or -1 when there isn't one.
    public private(set) var currentIndex = -1
    /// The shuffle switch. It stays on between lists, so a new list starts shuffled.
    public private(set) var isShuffled: Bool

    public init(isShuffled: Bool = false) {
        self.isShuffled = isShuffled
    }

    public var songs: [Song] { entries.map(\.song) }
    /// Up to `count` songs after the current one, in play order (N89's preloading).
    func songs(afterCurrent count: Int) -> [Song] {
        let start = max(currentIndex + 1, 0)
        guard start < entries.count else { return [] }
        return entries[start..<min(entries.count, start + count)].map(\.song)
    }
    /// Each place in the queue, in `songs`' order. Stays with its song when it moves.
    public var entryIDs: [UUID] { entries.map(\.id) }
    public var count: Int { entries.count }
    public var isEmpty: Bool { entries.isEmpty }
    public var current: Song? { entries.indices.contains(currentIndex) ? entries[currentIndex].song : nil }

    /// The list as it was given, before any shuffling.
    public var originalSongs: [Song] { (unshuffled ?? entries).map(\.song) }
    /// `originalSongs` without Auto DJ's songs not yet reached and the user's queue: the list the user started.
    var ownSongs: [Song] {
        (unshuffled ?? entries).filter { !$0.isAutoplay && !$0.isQueued && !$0.wasQueued }.map(\.song)
    }

    /// Identifies the place at `index`, so the player can tell whether its queued item is still right.
    func entryID(at index: Int) -> UUID? {
        entries.indices.contains(index) ? entries[index].id : nil
    }

    /// Whether the place at `index` is one of Auto DJ's songs not yet reached (the queue page's
    /// "Autoplay" group). They always come last.
    public func isAutoplay(at index: Int) -> Bool {
        entries.indices.contains(index) && entries[index].isAutoplay
    }

    /// Where Auto DJ's songs start: the first autoplay place, or `count` when there are none.
    public var autoplayStart: Int {
        entries.firstIndex(where: \.isAutoplay) ?? entries.count
    }

    /// How many songs come after the current one.
    public var upcomingCount: Int {
        current == nil ? 0 : entries.count - currentIndex - 1
    }

    /// The user's queue (N88): the places waiting in it, together and after the current song (the queue page's
    /// "Next in Queue"). Right after the current song, unless Previous has gone back into what played before:
    /// then what played after that place comes first. Empty, it sits right after the current song.
    public var queuedRange: Range<Int> {
        guard let first = entries.firstIndex(where: \.isQueued) else {
            let start = current == nil ? 0 : currentIndex + 1
            return start..<start
        }
        var end = first
        while end < entries.count, entries[end].isQueued { end += 1 }
        return first..<end
    }

    /// Whether the place at `index` came from the user's queue and has been reached: it doesn't start over.
    func wasQueued(at index: Int) -> Bool {
        entries.indices.contains(index) && entries[index].wasQueued
    }

    /// Where the queue starts over (Repeat All's wrap, the queue's end): the source's first place, or nil when
    /// only queued songs are left.
    var restartIndex: Int? {
        entries.indices.first { !entries[$0].isQueued && !entries[$0].wasQueued }
    }

    // MARK: Starting a list

    /// Replaces the queue. With shuffle on, the song at `startIndex` plays first and the rest are shuffled.
    /// `keepingQueue`: a new source (N88), so the songs waiting in the user's queue stay, right after the new
    /// current song, as Spotify keeps them.
    public mutating func load<G: RandomNumberGenerator>(
        _ songs: [Song], startIndex: Int = 0, keepingQueue: Bool = false, using generator: inout G
    ) {
        guard !songs.isEmpty else {
            clear()
            return
        }
        let waiting = keepingQueue ? entries.filter(\.isQueued) : []
        entries = songs.map { Entry(song: $0) }
        unshuffled = nil
        currentIndex = min(max(startIndex, 0), entries.count - 1)
        // A new list has no history: the tapped song first, the rest shuffled.
        if isShuffled { shuffleAroundCurrent(keepingHistory: false, using: &generator) }
        guard !waiting.isEmpty else { return }
        entries.insert(contentsOf: waiting, at: currentIndex + 1)
        if let currentID = entryID(at: currentIndex), let position = unshuffled?.firstIndex(where: { $0.id == currentID }) {
            unshuffled?.insert(contentsOf: waiting, at: position + 1)
        }
    }

    public mutating func load(_ songs: [Song], startIndex: Int = 0, keepingQueue: Bool = false) {
        var generator = SystemRandomNumberGenerator()
        load(songs, startIndex: startIndex, keepingQueue: keepingQueue, using: &generator)
    }

    /// An album's Play button: shuffle off, in order, from the first song.
    public mutating func loadInOrder(_ songs: [Song], keepingQueue: Bool = false) {
        isShuffled = false
        load(songs, keepingQueue: keepingQueue)
    }

    /// An album's Shuffle button: shuffle on, starting from a random song.
    public mutating func loadShuffled<G: RandomNumberGenerator>(
        _ songs: [Song], keepingQueue: Bool = false, using generator: inout G
    ) {
        isShuffled = true
        let start = songs.isEmpty ? 0 : Int.random(in: 0..<songs.count, using: &generator)
        load(songs, startIndex: start, keepingQueue: keepingQueue, using: &generator)
    }

    public mutating func loadShuffled(_ songs: [Song], keepingQueue: Bool = false) {
        var generator = SystemRandomNumberGenerator()
        loadShuffled(songs, keepingQueue: keepingQueue, using: &generator)
    }

    // MARK: Shuffle

    /// The shuffle button. The current song keeps playing either way.
    public mutating func setShuffle<G: RandomNumberGenerator>(_ isOn: Bool, using generator: inout G) {
        guard isOn != isShuffled else { return }
        isShuffled = isOn
        if isOn {
            if current != nil { shuffleAroundCurrent(keepingHistory: true, using: &generator) }
        } else if let unshuffled {
            let currentID = entryID(at: currentIndex)
            let waiting = entries.filter(\.isQueued).map(\.id)
            entries = unshuffled
            self.unshuffled = nil
            currentIndex = entries.firstIndex { $0.id == currentID } ?? -1
            if let currentID, currentIndex >= 0 {
                // The user's queue stays next, in its own order (N88); queued songs that have played and land
                // after the current song in the original order don't play again.
                let played = Set(entries[(currentIndex + 1)...].filter(\.wasQueued).map(\.id))
                entries.removeAll { played.contains($0.id) }
                currentIndex = entries.firstIndex { $0.id == currentID } ?? currentIndex
                placeQueue(after: currentID, order: waiting)
            }
            settleAutoplay()  // Auto DJ's songs stay the group at the end (D90).
        }
    }

    public mutating func setShuffle(_ isOn: Bool) {
        var generator = SystemRandomNumberGenerator()
        setShuffle(isOn, using: &generator)
    }

    /// `keepingHistory` (the shuffle button, N88, D364): the songs before the current one (what has played,
    /// queued songs included) stay as they are, so Previous still reaches them; only the source's songs after
    /// it are mixed. Without it (a new list) every other song is mixed and the current one comes first.
    private mutating func shuffleAroundCurrent<G: RandomNumberGenerator>(keepingHistory: Bool, using generator: inout G) {
        guard entries.indices.contains(currentIndex) else { return }
        let current = entries[currentIndex]
        if unshuffled == nil { unshuffled = entries }
        let history = keepingHistory ? Array(entries[..<currentIndex]) : []
        var rest = keepingHistory ? Array(entries[(currentIndex + 1)...]) : entries.filter { $0.id != current.id }
        // The user's queue stays next, unshuffled (N88); Auto DJ's songs stay after the user's, in their order.
        let waiting = rest.filter(\.isQueued)
        let autoplay = rest.filter(\.isAutoplay)
        rest.removeAll { $0.isAutoplay || $0.isQueued }
        rest.shuffle(using: &generator)
        entries = history + [current] + waiting + rest + autoplay
        currentIndex = history.count
    }

    // MARK: Moving through the queue

    /// Makes the place at `index` current. `startingOver`: Repeat All's wrap or the queue's end, which take
    /// out the queued songs that have played (they never start over, N88). A queued song reached leaves the
    /// user's queue; one played from the queue page passes over those queued before it. A place past the
    /// queue (tapped further down) keeps the queue next after it; going back (Previous) leaves it where it is,
    /// so what played after the new place comes first.
    public mutating func move(to index: Int, startingOver: Bool = false) {
        guard entries.indices.contains(index) else { return }
        let oldID = entryID(at: currentIndex)
        let target = entries[index]
        if startingOver { dropPlayedQueued(except: target.id) }
        guard var place = entries.firstIndex(where: { $0.id == target.id }) else { return }
        let queue = queuedRange
        if target.isQueued {
            for passed in entries[queue.lowerBound..<place].map(\.id) { markReached(passed) }
            markReached(target.id)
            if let oldID, oldID != target.id, unshuffled != nil {
                // Its place in the original order is where the source was, so shuffle off carries on from there.
                let entry = unshuffled!.first { $0.id == target.id }
                unshuffled!.removeAll { $0.id == target.id }
                if let entry {
                    let after = unshuffled!.firstIndex { $0.id == oldID }.map { $0 + 1 } ?? unshuffled!.count
                    unshuffled!.insert(entry, at: after)
                }
            }
        } else if !queue.isEmpty, place >= queue.upperBound {
            currentIndex = place
            placeQueue(after: target.id)
            place = entries.firstIndex { $0.id == target.id } ?? place
        }
        currentIndex = place
        settleAutoplay()
    }

    /// What plays when the current song ends by itself; nil at the end of the queue.
    public func indexAfterEnd(repeat mode: RepeatMode) -> Int? {
        guard current != nil else { return nil }
        return mode == .one ? currentIndex : indexForNext(repeat: mode)
    }

    /// What the Next button goes to; nil at the end of the queue. Repeat One doesn't hold it back.
    public func indexForNext(repeat mode: RepeatMode) -> Int? {
        guard current != nil else { return nil }
        if currentIndex < entries.count - 1 { return currentIndex + 1 }
        // Repeat All starts the source over: queued songs don't come back (N88).
        return mode == .all ? restartIndex : nil
    }

    /// What the Previous button goes to; nil at the start of the queue.
    public func indexForPrevious(repeat mode: RepeatMode) -> Int? {
        guard current != nil else { return nil }
        if currentIndex > 0 { return currentIndex - 1 }
        return mode == .all ? entries.count - 1 : nil
    }

    // MARK: Changing the queue

    /// Adds to the end of the user's songs: before Auto DJ's, if there are any (D90). If nothing is
    /// current, the first song becomes current.
    public mutating func append(_ songs: [Song]) {
        let new = songs.map { Entry(song: $0) }
        // Each order puts them before its own first Auto DJ song: a reorder while shuffled moves
        // the group in `entries` only, so the shuffled order's first one can sit later in `unshuffled`.
        entries.insert(contentsOf: new, at: entries.firstIndex(where: \.isAutoplay) ?? entries.count)
        if let order = unshuffled {
            unshuffled!.insert(contentsOf: new, at: order.firstIndex(where: \.isAutoplay) ?? order.count)
        }
        if current == nil, !entries.isEmpty { currentIndex = 0 }
    }

    /// Auto DJ's songs, at the very end (C21).
    public mutating func appendAutoplay(_ songs: [Song]) {
        guard current != nil else { return }
        let new = songs.map { Entry(song: $0, isAutoplay: true) }
        entries += new
        unshuffled? += new
    }

    /// Takes out Auto DJ's songs not yet reached (Auto DJ turned off, D90). Returns how many went.
    @discardableResult
    public mutating func removeAutoplay() -> Int {
        let ids = Set(entries.filter(\.isAutoplay).map(\.id))
        guard !ids.isEmpty else { return 0 }
        entries.removeAll { ids.contains($0.id) }
        unshuffled?.removeAll { ids.contains($0.id) }
        return ids.count
    }

    /// Add to Queue (N88): to the end of the user's queue. With nothing current they're the list itself.
    public mutating func enqueue(_ songs: [Song]) {
        guard current != nil else {
            append(songs)
            return
        }
        lineUpQueued(songs, at: queuedRange.upperBound)
    }

    /// Play Next (N88): at the top of the user's queue, in their own order. With nothing current they're the
    /// list itself.
    public mutating func insertNext(_ songs: [Song]) {
        guard current != nil else {
            append(songs)
            return
        }
        lineUpQueued(songs, at: queuedRange.lowerBound)
    }

    public mutating func insertNext(_ song: Song) {
        insertNext([song])
    }

    /// In the original order they follow the current song: their place there matters only once one is
    /// playing (`move`), as the queue's own order comes from the playing order.
    private mutating func lineUpQueued(_ songs: [Song], at index: Int) {
        let new = songs.map { Entry(song: $0, isQueued: true) }
        guard !new.isEmpty else { return }
        let currentID = entries[currentIndex].id
        entries.insert(contentsOf: new, at: index)
        if let position = unshuffled?.firstIndex(where: { $0.id == currentID }) {
            unshuffled?.insert(contentsOf: new, at: position + 1)
        }
        settleAutoplay()
    }

    /// The queue page's Clear on "Next in Queue" (N88): the songs waiting in the user's queue go. Returns how
    /// many went.
    @discardableResult
    public mutating func removeQueued() -> Int {
        let ids = Set(entries.filter(\.isQueued).map(\.id))
        guard !ids.isEmpty else { return 0 }
        let currentID = entryID(at: currentIndex)
        entries.removeAll { ids.contains($0.id) }
        unshuffled?.removeAll { ids.contains($0.id) }
        if let currentID { currentIndex = entries.firstIndex { $0.id == currentID } ?? currentIndex }
        return ids.count
    }

    /// Puts songs in at a place (the Mac's drop between the queue's rows, M7): before the song now at `index`, or
    /// at the end. `queued` (N88): dropped into the user's queue, so they're queued places, kept within it (a
    /// place outside it moves to its nearer edge); otherwise a place inside the queue moves to its end, so the
    /// queue stays together. In the original order they follow the song before that place, as `insertNext`'s
    /// do. Put among Auto DJ's songs, they and the Auto DJ songs before them become the user's (as a reorder
    /// there does). With nothing current, the first becomes current (and nothing is queued).
    public mutating func insert(_ songs: [Song], at index: Int, queued: Bool = false) {
        guard !songs.isEmpty else { return }
        var place = min(max(index, 0), entries.count)
        let isQueued = queued && current != nil
        if current != nil {
            let queue = queuedRange
            if isQueued {
                place = min(max(place, queue.lowerBound), queue.upperBound)
            } else if place > queue.lowerBound, place < queue.upperBound {
                place = queue.upperBound
            }
        }
        let new = songs.map { Entry(song: $0, isQueued: isQueued) }
        let before = place > 0 ? entries[place - 1].id : nil
        entries.insert(contentsOf: new, at: place)
        if unshuffled != nil {
            let position = before.flatMap { id in unshuffled!.firstIndex { $0.id == id } }.map { $0 + 1 } ?? 0
            unshuffled!.insert(contentsOf: new, at: position)
        }
        if current == nil || currentIndex < 0 {
            currentIndex = 0
        } else if place <= currentIndex {
            currentIndex += new.count
        }
        settleAutoplay()
    }

    /// Removes the song at `index`. Returns true when it was the current one: the song now at
    /// `currentIndex` (the next one, or the new last one) has replaced it.
    @discardableResult
    public mutating func remove(at index: Int) -> Bool {
        guard entries.indices.contains(index) else { return false }
        let removed = entries.remove(at: index)
        unshuffled?.removeAll { $0.id == removed.id }
        if entries.isEmpty {
            unshuffled = nil
            currentIndex = -1
            return true
        }
        if index < currentIndex {
            currentIndex -= 1
            return false
        }
        guard index == currentIndex else { return false }
        currentIndex = min(currentIndex, entries.count - 1)
        // A queued song taking the removed one's place has been reached (N88).
        markReached(entries[currentIndex].id)
        settleAutoplay()
        return true
    }

    /// Moves a song. `newIndex` counts positions before the song is taken out, as Flutter's
    /// `ReorderableListView` and SwiftUI's `onMove` both do.
    public mutating func reorder(from oldIndex: Int, to newIndex: Int) {
        guard entries.indices.contains(oldIndex), (0...entries.count).contains(newIndex) else { return }
        let currentID = entryID(at: currentIndex)
        // The user's queue stays together after the place before it (N88), in its new order.
        let queue = queuedRange
        var anchor = queue.isEmpty || queue.lowerBound == 0 ? nil : queue.lowerBound - 1
        if let at = anchor, at == oldIndex, at != currentIndex { anchor = at > 0 ? at - 1 : nil }
        let anchorID = anchor.map { entries[$0].id }
        let target = oldIndex < newIndex ? newIndex - 1 : newIndex
        let entry = entries.remove(at: oldIndex)
        entries.insert(entry, at: target)
        if let currentID { currentIndex = entries.firstIndex { $0.id == currentID } ?? currentIndex }
        if let anchorID { placeQueue(after: anchorID) }
        settleAutoplay()
    }

    /// Puts the user's queue (N88) together right after the place `anchorID`, in `order` (else its playing order).
    private mutating func placeQueue(after anchorID: UUID, order: [UUID]? = nil) {
        var byID: [UUID: Entry] = [:]
        for entry in entries where entry.isQueued { byID[entry.id] = entry }
        guard !byID.isEmpty else { return }
        let waiting = (order ?? entries.filter(\.isQueued).map(\.id)).compactMap { byID.removeValue(forKey: $0) }
            + entries.filter { $0.isQueued && byID[$0.id] != nil }
        let currentID = entryID(at: currentIndex)
        entries.removeAll(where: \.isQueued)
        let at = entries.firstIndex { $0.id == anchorID }.map { $0 + 1 }
            ?? entries.firstIndex { $0.id == currentID }.map { $0 + 1 } ?? entries.count
        entries.insert(contentsOf: waiting, at: at)
        if let currentID { currentIndex = entries.firstIndex { $0.id == currentID } ?? currentIndex }
    }

    /// A queued place reached: it leaves the user's queue and stays as history (N88), in both orders.
    private mutating func markReached(_ id: UUID) {
        if let at = entries.firstIndex(where: { $0.id == id }), entries[at].isQueued {
            entries[at].isQueued = false
            entries[at].wasQueued = true
        }
        if let at = unshuffled?.firstIndex(where: { $0.id == id }), unshuffled![at].isQueued {
            unshuffled![at].isQueued = false
            unshuffled![at].wasQueued = true
        }
    }

    /// Takes out the queued songs that have played, but `keep` (N88): the source starts over without them.
    private mutating func dropPlayedQueued(except keep: UUID) {
        let currentID = entryID(at: currentIndex)
        let played = Set(entries.filter { $0.wasQueued && $0.id != keep }.map(\.id))
        guard !played.isEmpty else { return }
        entries.removeAll { played.contains($0.id) }
        unshuffled?.removeAll { played.contains($0.id) }
        currentIndex = entries.firstIndex { $0.id == currentID } ?? entries.firstIndex { $0.id == keep } ?? -1
    }

    /// Keeps Auto DJ's songs a group at the end: the current song and those before it are no longer
    /// autoplay, nor is one moved among the user's songs.
    private mutating func settleAutoplay() {
        guard entries.contains(where: \.isAutoplay) else { return }
        let lastOwn = entries.lastIndex { !$0.isAutoplay } ?? -1
        let settled = max(lastOwn, currentIndex)
        guard settled >= 0 else { return }
        var ids = Set<UUID>()
        for index in 0...min(settled, entries.count - 1) where entries[index].isAutoplay {
            entries[index].isAutoplay = false
            ids.insert(entries[index].id)
        }
        guard !ids.isEmpty, unshuffled != nil else { return }
        for index in unshuffled!.indices where ids.contains(unshuffled![index].id) {
            unshuffled![index].isAutoplay = false
        }
    }

    public mutating func clear() {
        entries = []
        unshuffled = nil
        currentIndex = -1
    }

    /// Changes every queued copy of a song (a new favourite or rating).
    public mutating func updateSongs(id: String, _ change: (inout Song) -> Void) {
        for index in entries.indices where entries[index].song.id == id {
            change(&entries[index].song)
        }
        guard unshuffled != nil else { return }
        for index in unshuffled!.indices where unshuffled![index].song.id == id {
            change(&unshuffled![index].song)
        }
    }
}

// MARK: - Saving

extension PlayQueue {
    /// The queue as it's saved between launches.
    public struct Saved: Codable, Sendable, Equatable {
        public var songs: [Song]
        /// Positions in `songs`, in the original order; nil unless shuffled.
        public var originalOrder: [Int]?
        public var currentIndex: Int
        /// Finds the song again if the index turns out to be wrong (Flutter keeps both too).
        public var currentSongID: String?
        /// Where Auto DJ's songs start in `songs` (C21); nil when there are none. Older saves have none.
        public var autoplayStart: Int?
        /// The places in `songs` waiting in the user's queue (N88); nil when there are none. Older saves have none.
        public var queuedPlaces: [Int]? = nil
        /// The places in `songs` that came from the user's queue and have played (N88); nil when there are none.
        public var playedQueuedPlaces: [Int]? = nil
    }

    public var saved: Saved {
        let originalOrder = unshuffled.map { (original: [Entry]) -> [Int] in
            // One lookup for the whole queue: this runs at every save, and a queue can be a library.
            var positions: [UUID: Int] = [:]
            for (index, entry) in entries.enumerated() where positions[entry.id] == nil {
                positions[entry.id] = index
            }
            return original.compactMap { positions[$0.id] }
        }
        let start = autoplayStart
        let queued = entries.indices.filter { entries[$0].isQueued }
        let played = entries.indices.filter { entries[$0].wasQueued }
        return Saved(
            songs: songs,
            originalOrder: originalOrder,
            currentIndex: currentIndex,
            currentSongID: current?.id,
            autoplayStart: start < entries.count ? start : nil,
            queuedPlaces: queued.isEmpty ? nil : queued,
            playedQueuedPlaces: played.isEmpty ? nil : played
        )
    }

    public init(saved: Saved, isShuffled: Bool) {
        self.init(isShuffled: isShuffled)
        entries = saved.songs.map { Entry(song: $0) }
        guard !entries.isEmpty else { return }
        for place in saved.queuedPlaces ?? [] where entries.indices.contains(place) { entries[place].isQueued = true }
        for place in saved.playedQueuedPlaces ?? [] where entries.indices.contains(place) { entries[place].wasQueued = true }
        if let order = saved.originalOrder, order.allSatisfy({ entries.indices.contains($0) }) {
            unshuffled = order.map { entries[$0] }
        }
        var index = min(max(saved.currentIndex, 0), entries.count - 1)
        if entries[index].song.id != saved.currentSongID,
           let found = entries.firstIndex(where: { $0.song.id == saved.currentSongID }) {
            index = found
        }
        currentIndex = index
        if let start = saved.autoplayStart, entries.indices.contains(start) {
            for position in start..<entries.count { entries[position].isAutoplay = true }
            let ids = Set(entries[start...].map(\.id))
            if unshuffled != nil {
                for position in unshuffled!.indices where ids.contains(unshuffled![position].id) {
                    unshuffled![position].isAutoplay = true
                }
            }
            settleAutoplay()
        }
    }
}

extension Song {
    /// Two copies of the same queue list: same songs in the same order.
    static func sameIDs(_ left: [Song], _ right: [Song]) -> Bool {
        left.count == right.count && zip(left, right).allSatisfy { $0.id == $1.id }
    }
}
