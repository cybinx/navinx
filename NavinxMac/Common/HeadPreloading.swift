import PlaybackKit
import SubsonicKit
import SwiftUI

/// N89 (D368; the iPhone's `Navinx/Common/HeadPreloading.swift`, M21): a page's songs likely to be started next have their first seconds fetched ahead for the own
/// engine, once the page has stayed about a second; leaving the page stops it. The player decides which
/// songs qualify and what the network allows.
struct HeadPreloading: ViewModifier {
    @Environment(PlayerModel.self) private var player
    let songs: [Song]
    let place: PreloadPlace

    func body(content: Content) -> some View {
        content
            .task(id: songs.map(\.id)) {
                guard !songs.isEmpty else { return }
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                player.preloads.want(songs, from: place)
            }
            .onDisappear { player.preloads.drop(place) }
    }
}

extension View {
    /// Fetches the first seconds of `songs` (the first few) ahead, from `place`, while this view is shown.
    func preloadsHeads(of songs: [Song], from place: PreloadPlace) -> some View {
        // The first few only: the player takes at most three from a page, eight from Home.
        modifier(HeadPreloading(songs: Array(songs.prefix(8)), place: place))
    }
}
