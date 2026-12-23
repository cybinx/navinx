#if DEBUG
import Foundation
import SharedKit
import UIKit

extension CarContentHost {
    /// Debug builds, when asked: fixed rows in place of the real content, so the car's screens can be looked
    /// at with known rows and states (C71). Launch with `-CarStandIn` (or `-CarStandInState <state>`).
    static var standIn: (any CarContent)? {
        let arguments = ProcessInfo.processInfo.arguments
        guard arguments.contains("-CarStandIn") || arguments.contains("-CarStandInState") else { return nil }
        return CarStandIn()
    }
}

/// Fixed rows covering every row kind and every state (C71 part A): rows that open and rows that play, with
/// and without a cover, section titles, the current-song mark, an empty page with its text, an A–Z step
/// past the car's row limit, and rows that play instead of opening when no screen is left.
/// - `-CarStandInState connecting|signedOut|locked|unreachable|offline`: start in that state.
/// - Library → "Try Each State": every state in turn, 4 s each, then back to ready.
/// - Library → "Can't Play": answers `IntentAnswer.unreachable` (the alert).
/// - Library → "Change the Library" (part C): 3 s later, Playlists and Up Next turn by one row, sent as
///   `.library` and `.queue` (go back to watch the pages fill again in place).
final class CarStandIn: CarContent {
    private(set) var state: CarState
    private(set) var isCurrentSongFavorite = false
    /// The playing song: the list it was played from and its place there.
    private var current: (list: CarDestination, index: Int)? = (.album(id: "a0"), 1)
    private var listeners: [UUID: AsyncStream<CarChange>.Continuation] = [:]
    private var stateCycle: Task<Void, Never>?
    /// Bumped by "Change the Library": Playlists and Up Next turn by this many rows.
    private var revision = 0

    private static let statesRow = "standin.states"
    private static let failsRow = "standin.fails"
    private static let changeRow = "standin.change"
    private static let words = [
        "Amber", "Breeze", "Cinder", "Dawn", "Echo", "Fable", "Glass", "Harbor", "Ivory", "Juniper", "Kite",
        "Lumen", "Meadow", "Nova", "Orbit", "Prism", "Quartz", "River", "Static", "Tide", "Umber", "Velvet",
        "Willow", "Xenon", "Yonder", "Zephyr",
    ]

    init() {
        state = switch UserDefaults.standard.string(forKey: "CarStandInState") {
        case "connecting": .connecting
        case "signedOut": .signedOut
        case "locked": .locked
        case "unreachable": .unreachable
        case "offline": .ready(isOnline: false)
        default: .ready(isOnline: true)
        }
    }

    func tabs() -> [CarTab] {
        [
            CarTab(id: "home", title: "Home", symbol: "music.note.house", destination: .home),
            CarTab(id: "new", title: "New", symbol: "square.grid.2x2", destination: .new),
            CarTab(id: "playlists", title: "Playlists", symbol: "music.note.list", destination: .playlists),
            CarTab(id: "library", title: "Library", symbol: "rectangle.stack", destination: .library),
        ]
    }

    func page(_ destination: CarDestination, limits: CarLimits) async -> CarPage {
        try? await Task.sleep(for: .milliseconds(250))
        return Self.cut(build(destination, limits: limits), to: limits)
    }

    func perform(_ command: CarPlayCommand) async throws(IntentAnswer) {
        try? await Task.sleep(for: .milliseconds(250))
        switch command {
        case .request(.playlist(id: Self.failsRow, _)):
            throw .unreachable
        case .request(.playlist(id: Self.statesRow, _)):
            cycleStates()
        case .request(.playlist(id: Self.changeRow, _)):
            changeLater()
        case .request(.album(let id, _)):
            current = (.album(id: id), 0)
        case .request:
            current = (.queue, 0)
        case .songs(let list, let index):
            current = (list, index)
        case .queue(let index):
            current = (.queue, index)
        case .toggleFavorite:
            isCurrentSongFavorite.toggle()
        case .toggleShuffle, .cycleRepeat:
            // No player here: the system's buttons show the player's modes, which don't change.
            break
        }
        send(.song)
    }

    /// The album the playing song was played from, else the first; none when not ready.
    var currentSongID: String? { current.map { Self.songID($0.index, in: $0.list) } }

    var currentSongAlbum: CarDestination? {
        guard let current, case .ready = state else { return nil }
        if case .album = current.list { return current.list }
        return .album(id: "a0")
    }

    func cover(_ cover: CarCover, pixels: Int) async -> UIImage? {
        try? await Task.sleep(for: .milliseconds(150))
        let hue = CGFloat(cover.id.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF } % 360) / 360
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = CGSize(width: pixels, height: pixels)
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor(hue: hue, saturation: 0.55, brightness: 0.85, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            UIColor(hue: hue, saturation: 0.7, brightness: 0.55, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: size.height * 0.6, width: size.width, height: size.height * 0.4))
        }
    }

    func changes() -> AsyncStream<CarChange> {
        let (stream, continuation) = AsyncStream<CarChange>.makeStream()
        let id = UUID()
        listeners[id] = continuation
        continuation.onTermination = { [weak self] _ in Task { @MainActor in self?.listeners[id] = nil } }
        return stream
    }

    // MARK: - The pages

    private func build(_ destination: CarDestination, limits: CarLimits) -> CarPage {
        switch destination {
        case .home:
            CarPage(title: "Home", sections: [
                CarSection(title: "Jump back in", rows: (0..<4).map { albumRow($0, limits: limits) }),
                CarSection(title: "Your Playlists", rows: (0..<3).map { playlistRow($0, limits: limits) }),
                CarSection(title: "Your Top Hits", rows: (0..<5).map { songRow($0, in: .home, album: $0) }),
            ])
        case .new:
            if state == .ready(isOnline: false) {
                CarPage(title: "New", sections: [], emptyText: "New needs your server")
            } else {
                CarPage(title: "New", sections: [CarSection(rows: [
                    "Featured", "Fresh From Artists You Play", "Rediscover", "Recently Added", "Mix For You",
                ].map { CarRow(id: $0, title: $0, symbol: "sparkles", action: .open(.newSection($0))) })])
            }
        case .newSection(let title):
            title == "Rediscover"
                ? CarPage(title: title, sections: [], emptyText: "Nothing to show yet")
                : CarPage(title: title, sections: [CarSection(rows: (4..<12).map { albumRow($0, limits: limits) })])
        case .playlists:
            CarPage(title: "Playlists", sections: [CarSection(rows: (0..<8).map {
                playlistRow($0 + revision, limits: limits)
            })])
        case .library:
            CarPage(title: "Library", sections: [
                CarSection(rows: [
                    CarRow(id: "favorites", title: "Liked Songs", symbol: "heart.fill", action: .open(.favorites)),
                    CarRow(id: "downloads", title: "Downloaded Songs", symbol: "arrow.down.circle.fill",
                           action: .open(.downloads)),
                    CarRow(id: "albums", title: "Albums", symbol: "square.stack", action: .open(.albums(letter: nil))),
                    CarRow(id: "artists", title: "Artists", symbol: "music.mic", action: .open(.artists(letter: nil))),
                ]),
                CarSection(title: "Playlists", rows: (0..<3).map { playlistRow($0, limits: limits) }),
                CarSection(title: "Stand-in", rows: [
                    CarRow(id: Self.statesRow, title: "Try Each State", subtitle: "4 seconds each, then back",
                           symbol: "arrow.triangle.2.circlepath",
                           action: .play(.request(.playlist(id: Self.statesRow, shuffle: false)))),
                    CarRow(id: Self.failsRow, title: "Can't Play", subtitle: "Answers that the server can't be reached",
                           symbol: "exclamationmark.triangle",
                           action: .play(.request(.playlist(id: Self.failsRow, shuffle: false)))),
                    CarRow(id: Self.changeRow, title: "Change the Library",
                           subtitle: "Playlists and Up Next turn in 3 seconds", symbol: "arrow.clockwise",
                           action: .play(.request(.playlist(id: Self.changeRow, shuffle: false)))),
                ]),
            ])
        case .albums(let letter):
            CarPage(title: letter ?? "Albums", sections: [CarSection(rows: lettered(
                count: Self.words.count * 2, letter: letter, limits: limits, open: { .albums(letter: $0) },
                row: { self.albumRow($0, limits: limits) }
            ))])
        case .artists(let letter):
            CarPage(title: letter ?? "Artists", sections: [CarSection(rows: lettered(
                count: Self.words.count * 2, letter: letter, limits: limits, open: { .artists(letter: $0) },
                row: { self.artistRow($0, limits: limits) }
            ))])
        case .favorites:
            CarPage(title: "Liked Songs", sections: [CarSection(rows: (0..<15).map {
                songRow($0, in: .favorites, album: $0 % 6)
            })])
        case .downloads:
            CarPage(title: "Downloaded Songs", sections: [], emptyText: "No downloaded songs")
        case .album(let id):
            CarPage(title: Self.albumTitle(Self.number(id)), sections: [
                CarSection(rows: playAndShuffle { .album(id: id, shuffle: $0) }),
                CarSection(rows: (0..<10).map { songRow($0, in: destination, album: Self.number(id)) }),
            ])
        case .artist(let id):
            CarPage(title: Self.artistTitle(Self.number(id)), sections: [
                CarSection(rows: [CarRow(id: "play", title: "Play", symbol: "play.fill",
                                         action: .play(.request(.artist(id: id, shuffle: false))))]),
                CarSection(title: "Albums", rows: (0..<3).map { albumRow(Self.number(id) + $0 * 7, limits: limits) }),
            ])
        case .playlist(let id):
            CarPage(title: Self.playlistTitle(Self.number(id)), sections: [
                CarSection(rows: playAndShuffle { .playlist(id: id, shuffle: $0) }),
                CarSection(rows: (0..<20).map { songRow($0, in: destination, album: $0 % 9) }),
            ])
        case .queue:
            CarPage(title: "Up Next", sections: [CarSection(rows: (0..<12).map { index in
                var row = songRow(index, in: .queue, album: (index + revision) % 5)
                row.action = .play(.queue(index: index))
                return row
            })])
        }
    }

    private func playAndShuffle(_ request: (Bool) -> PlayRequest) -> [CarRow] {
        [
            CarRow(id: "play", title: "Play", symbol: "play.fill", action: .play(.request(request(false)))),
            CarRow(id: "shuffle", title: "Shuffle", symbol: "shuffle", action: .play(.request(request(true)))),
        ]
    }

    /// The whole list, or past the car's limit, its letters (each opening that letter's part).
    private func lettered(
        count: Int, letter: String?, limits: CarLimits, open: (String) -> CarDestination, row: (Int) -> CarRow
    ) -> [CarRow] {
        let all = 0..<count
        if let letter { return all.filter { Self.words[$0 % Self.words.count].hasPrefix(letter) }.map(row) }
        guard count > limits.items else { return all.map(row) }
        return Self.words.map { String($0.prefix(1)) }.map { letter in
            CarRow(id: "letter-\(letter)", title: letter, action: .open(open(letter)))
        }
    }

    private func albumRow(_ number: Int, limits: CarLimits) -> CarRow {
        let id = "a\(number)"
        return CarRow(id: id, title: Self.albumTitle(number), subtitle: Self.artistTitle(number % 9),
                      cover: CarCover(id: id), action: opening(.album(id: id), else: .album(id: id, shuffle: false),
                                                               limits: limits))
    }

    private func artistRow(_ number: Int, limits: CarLimits) -> CarRow {
        let id = "r\(number)"
        return CarRow(id: id, title: Self.artistTitle(number), cover: CarCover(id: id),
                      action: opening(.artist(id: id), else: .artist(id: id, shuffle: false), limits: limits))
    }

    /// Even playlists have a cover, odd ones a symbol.
    private func playlistRow(_ number: Int, limits: CarLimits) -> CarRow {
        let id = "p\(number)"
        return CarRow(id: id, title: Self.playlistTitle(number), subtitle: "\(10 + number * 3) songs",
                      cover: number.isMultiple(of: 2) ? CarCover(id: id) : nil,
                      symbol: number.isMultiple(of: 2) ? nil : "music.note.list",
                      action: opening(.playlist(id: id), else: .playlist(id: id, shuffle: false), limits: limits))
    }

    private func songRow(_ index: Int, in list: CarDestination, album: Int) -> CarRow {
        CarRow(id: "s\(index)", title: "Track \(index + 1)", subtitle: Self.artistTitle(album % 9),
               cover: CarCover(id: "a\(album)"), action: .play(.songs(of: list, startAt: index)),
               isCurrentSong: current.map { $0.list == list && $0.index == index } ?? false,
               songID: Self.songID(index, in: list))
    }

    private static func songID(_ index: Int, in list: CarDestination) -> String { "\(list)-\(index)" }

    /// With no screen left under this one, a row that would open plays instead.
    private func opening(_ destination: CarDestination, else request: PlayRequest, limits: CarLimits) -> CarAction {
        limits.screensLeft > 0 ? .open(destination) : .play(.request(request))
    }

    private static func albumTitle(_ number: Int) -> String {
        words[number % words.count] + (number < words.count ? "" : " II")
    }

    private static func artistTitle(_ number: Int) -> String { "The \(words[(number * 7) % words.count]) Band" }
    private static func playlistTitle(_ number: Int) -> String { "Mix \(words[(number * 5) % words.count])" }
    private static func number(_ id: String) -> Int { Int(id.dropFirst()) ?? 0 }

    /// Sections and rows past the car's limits dropped, the first ones kept.
    private static func cut(_ page: CarPage, to limits: CarLimits) -> CarPage {
        var page = page
        var left = limits.items
        page.sections = page.sections.prefix(limits.sections).map { section in
            var section = section
            section.rows = Array(section.rows.prefix(max(left, 0)))
            left -= section.rows.count
            return section
        }.filter { !$0.rows.isEmpty }
        return page
    }

    // MARK: - States and changes

    private func cycleStates() {
        stateCycle?.cancel()
        stateCycle = Task {
            for next in [CarState.connecting, .signedOut, .locked, .unreachable, .ready(isOnline: false),
                         .ready(isOnline: true)] {
                try? await Task.sleep(for: .seconds(next == .connecting ? 1 : 4))
                if Task.isCancelled { return }
                state = next
                send(.state)
            }
        }
    }

    private func changeLater() {
        Task {
            try? await Task.sleep(for: .seconds(3))
            revision += 1
            send(.library)
            send(.queue)
        }
    }

    private func send(_ change: CarChange) {
        for listener in listeners.values { listener.yield(change) }
    }
}
#else
extension CarContentHost {
    /// Release builds have no stand-in.
    static var standIn: (any CarContent)? { nil }
}
#endif
