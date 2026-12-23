import SwiftUI

/// Where the main window shows the player (M5, D321): the right-hand pane with its two faces, Lyrics and Queue
/// (Apple Music's on the Mac), and the full player over the window.
@Observable
final class PlayerPanes {
    enum Face: Hashable { case lyrics, queue }

    var showsPane = false
    var face: Face = .queue
    var showsFullPlayer = false
    /// What stands beside the cover in the full player: the lyrics (the start), the queue, or nothing.
    var fullAside: Face? = .lyrics

    /// The bar's Lyrics and Queue: the pane on that face, or closed when it already shows it (Apple Music's).
    func toggle(_ face: Face) {
        if isShowing(face) {
            showsPane = false
        } else {
            self.face = face
            showsPane = true
        }
    }

    func isShowing(_ face: Face) -> Bool { showsPane && self.face == face }

    /// The full player's Lyrics and Queue buttons: that one beside the cover, or none (the iPhone's pages).
    func toggleFull(_ face: Face) {
        fullAside = fullAside == face ? nil : face
    }
}
