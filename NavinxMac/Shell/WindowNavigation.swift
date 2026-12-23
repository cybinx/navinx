import AppCore
import Observation
import SwiftUI

/// What the sidebar opens (M3): the iPhone's tabs, the Library's rows with the three browse lists, and the
/// account's playlists (D311).
enum SidebarItem: Hashable {
    case home, new, hub, search
    case albums, artists, songs, liked, downloaded
    case allPlaylists, playlist(String)
}

/// The window's place and its history, for the toolbar's back and forward (Apple Music's): a place is the
/// sidebar's item and the pages pushed on it. Choosing another item or pushing a page is a step; back and
/// forward walk the steps.
@MainActor @Observable
final class WindowNavigation {
    struct Place: Hashable {
        var item: SidebarItem
        var path: [LibraryRoute]
        /// Which step made it (M6): a place gone back to is the same step, with its scroll position kept.
        var stamp = 0
    }

    /// Where the window is: the page shown is made again for each place. One value, so a step is one change.
    private(set) var place = Place(item: .home, path: [])
    private var back: [Place] = []
    private var forward: [Place] = []
    private var stamps = 0
    /// The page shown is about to give way to another (its scroll position is kept, M6).
    @ObservationIgnored var willLeave: (Place) -> Void = { _ in }
    /// Back or Forward brought a place back (its scroll position is put back, M6).
    @ObservationIgnored var didReturn: (Place) -> Void = { _ in }

    var item: SidebarItem { place.item }
    var path: [LibraryRoute] { place.path }
    var canGoBack: Bool { !back.isEmpty }
    var canGoForward: Bool { !forward.isEmpty }

    func select(_ new: SidebarItem) {
        guard new != item || !path.isEmpty else { return }
        step(to: Place(item: new, path: []))
    }

    func open(_ route: LibraryRoute) {
        step(to: Place(item: item, path: path + [route]))
    }

    /// Another sidebar item with a page on it, in one step (a link asked while the server's tab was shown).
    func open(_ route: LibraryRoute, on newItem: SidebarItem) {
        step(to: Place(item: newItem, path: [route]))
    }

    /// Leaves the page shown: the page under it, or Home when it's a sidebar item's own page (a deleted playlist).
    func closePage() {
        if path.isEmpty {
            select(.home)
        } else {
            step(to: Place(item: item, path: Array(path.dropLast())))
        }
    }

    func goBack() {
        guard let previous = back.popLast() else { return }
        forward.append(place)
        apply(previous)
        didReturn(previous)
    }

    func goForward() {
        guard let next = forward.popLast() else { return }
        back.append(place)
        apply(next)
        didReturn(next)
    }

    private func step(to new: Place) {
        back.append(place)
        forward.removeAll()
        stamps += 1
        var new = new
        new.stamp = stamps
        apply(new)
    }

    private func apply(_ new: Place) {
        willLeave(place)
        place = new
    }
}
