import Observation
import SwiftUI

/// Settings → Display → Appearance: the theme and the accent colour (Flutter `ThemeService`), kept
/// in `UserDefaults`. One model for the app (`shared`), so `Palette.accent` can read it anywhere and
/// every view that draws the accent redraws when it changes.
@Observable
public final class AppearanceModel {
    public static let shared = AppearanceModel()

    public nonisolated enum Theme: String, CaseIterable, Identifiable, Sendable {
        case system, light, dark
        public var id: Self { self }

        public var title: String {
            switch self {
            case .system: "System"
            case .light: "Light"
            case .dark: "Dark"
            }
        }

        public var systemImage: String {
            switch self {
            case .system: "circle.lefthalf.filled"
            case .light: "sun.max.circle.fill"
            case .dark: "moon.circle.fill"
            }
        }
    }

    /// Flutter `AccentColor`, without Material You, which on an iPhone is a fixed purple (D64).
    /// Red is the default again since M9 and N84 (the default colour on both the Mac
    /// and iOS); purple was C54's (D193). Anyone who chose a colour keeps it.
    public nonisolated enum Accent: String, CaseIterable, Identifiable, Sendable {
        case red, pink, orange, yellow, green, blue, purple
        public var id: Self { self }

        /// The accent of anyone who never chose one. A choice that was made is kept as it is.
        public static let standard: Self = .red

        public var hex: UInt32 {
            switch self {
            case .red: 0xFA243C
            case .pink: 0xFC5C65
            case .orange: 0xFF9500
            case .yellow: 0xFFCC00
            case .green: 0x1DB954
            case .blue: 0x007AFF
            case .purple: 0x8B5CF6
            }
        }

        public var color: Color { Color(hex: hex) }
        public var title: String { rawValue.capitalized }
    }

    public static let themeKey = "app_theme_mode"
    public static let accentKey = "app_accent_color"

    public var theme: Theme {
        didSet {
            defaults.set(theme.rawValue, forKey: Self.themeKey)
            applyToWindows()
        }
    }

    public var accent: Accent {
        didSet {
            defaults.set(accent.rawValue, forKey: Self.accentKey)
            applyToWindows()
        }
    }

    @ObservationIgnored private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        theme = defaults.string(forKey: Self.themeKey).flatMap(Theme.init) ?? .system
        accent = defaults.string(forKey: Self.accentKey).flatMap(Accent.init) ?? Accent.standard
    }

    /// Hands the theme and the accent to the app's windows, after every change; each app sets it at launch
    /// (the iPhone's: `AppearanceWindows.swift`). Nothing until then.
    @ObservationIgnored public var applyToWindows: () -> Void = {}
}
