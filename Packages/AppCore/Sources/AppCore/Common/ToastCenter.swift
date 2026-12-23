import Foundation
import Observation

/// Flutter's floating `SnackBar`s ("Connected to …", "Error copied to clipboard"): a short message
/// at the bottom for 2 seconds. The root view shows it outside the tabs, and each tab over its own pages
/// (`showsToasts`), so it outlives the screen that raised it.
@Observable
public final class ToastCenter {
    public struct Toast: Identifiable, Equatable {
        public let id = UUID()
        public let text: String
        /// Flutter's green check before the text.
        public let showsCheckmark: Bool
        /// Flutter's plain icon before the text.
        public let systemImage: String?
    }

    public private(set) var current: Toast?

    public init() {}

    public func show(_ text: String, checkmark: Bool = false, systemImage: String? = nil) {
        let toast = Toast(text: text, showsCheckmark: checkmark, systemImage: systemImage)
        current = toast
        Task {
            try? await Task.sleep(for: .seconds(2))
            if current?.id == toast.id { current = nil }
        }
    }
}
