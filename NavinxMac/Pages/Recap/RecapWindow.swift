import AppCore
import SwiftUI

/// Navinx Playback on a Mac (M6, D324): the iPhone's recap (`RecapView`, shared) in a window of its own, the
/// story's shape (440×820 at first, at least 380×680), always dark, its title bar hidden. Opened from Home's
/// banner in season and from Settings › About all year, as on the iPhone; opening it pauses the music, as there.
/// A click on the left third goes back and anywhere else on (the iPhone's taps); Left and Right do the same,
/// Space holds (the long press); Esc or the story's × closes the window.
struct RecapWindow: View {
    static let id = "recap"

    @Environment(OpenAccount.self) private var openAccount
    @Environment(\.dismissWindow) private var dismissWindow
    /// With the main window closed there's no synced library: the recap reads the server alone.
    @State private var standIn = LibraryModel()

    var body: some View {
        RecapView()
            .environment(openAccount.library ?? standIn)
            .frame(minWidth: 380, minHeight: 680)
            .background(Color(hex: 0x05060A))
            .background {
                Button("Close") { dismissWindow(id: Self.id) }
                    .keyboardShortcut(.cancelAction)
                    .hidden()
            }
            .task { pageNote("recap window: the main window's library \(openAccount.library != nil)") }
    }
}
