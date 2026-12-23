import Foundation
import Observation
import SharedKit

// `AppDestination` and `NavinxLink` (the links) are `SharedKit`'s since C40: the widgets make links too.

/// The page waiting to be shown; `MainTabView` takes it once the app's tabs are up.
@Observable
public final class AppNavigator {
    /// The one the app uses, for the scene delegate (the icon's quick actions) too.
    public static let shared = AppNavigator()

    public private(set) var pending: AppDestination?
    /// Search's text from a request, taken by `SearchView`.
    public var searchText: String?

    public func open(_ destination: AppDestination) {
        pending = destination
    }

    /// Signed out, or another server: a page asked for before isn't this one's to open.
    public func clear() {
        pending = nil
        searchText = nil
    }

    /// Hands the pending page over, once.
    public func take() -> AppDestination? {
        defer { pending = nil }
        return pending
    }
}
