import AppCore
import PlaybackKit
import SubsonicKit
import SwiftUI

/// The right-hand pane (M5, D321): Apple Music's on the Mac, with two faces, Lyrics and Queue, switched at its top
/// and from the player bar's buttons. The Duo's split (N69) is the model: now playing beside the content.
struct NowPlayingPane: View {
    @Environment(PlayerPanes.self) private var panes
    @Environment(PlayerModel.self) private var player

    var body: some View {
        @Bindable var panes = panes
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Picker("Now Playing", selection: $panes.face) {
                    Label("Lyrics", systemImage: "quote.bubble").tag(PlayerPanes.Face.lyrics)
                    Label("Queue", systemImage: "list.bullet").tag(PlayerPanes.Face.queue)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: .infinity)
                if panes.face == .lyrics {
                    TranslateButton()
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 4)
            Group {
                if player.currentSong == nil {
                    // Nothing playing: the pane waits (the bar is gone too).
                    Text("No songs in queue")
                        .font(.system(size: 16))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    switch panes.face {
                    case .lyrics: LyricsReader(fontSize: 20)
                    case .queue: QueueList()
                    }
                }
            }
            .frame(maxHeight: .infinity)
        }
        .inspectorColumnWidth(min: 260, ideal: 320, max: 460)
    }
}
