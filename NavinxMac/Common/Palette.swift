import AppCore
import AppKit
import SwiftUI

/// The iPhone's `Palette` (`Navinx/Common/Palette.swift`), the same names and colours, on AppKit's dynamic colours:
/// the files the Mac shares with the iPhone (`SettingsPieces`, `Toast`) read these.
enum Palette {
    static let background = Color(light: 0xF2F2F7, dark: 0x000000)
    static let surface = Color(light: 0xFFFFFF, dark: 0x121212)
    static let card = Color(light: 0xFFFFFF, dark: 0x181818)
    static let secondaryText = Color(light: 0x8E8E93, dark: 0xB3B3B3)
    static let divider = Color(light: 0xE5E5EA, dark: 0x404040)
    static let fieldFill = Color(light: 0xF3F4F6, dark: 0x222222)
    static let hairline = Color(light: .black.withAlphaComponent(0.06), dark: .white.withAlphaComponent(0.10))
    static let accentRed = Color(hex: 0xFA243C)
    /// The accent chosen in Settings › Appearance; read in a view's body, it redraws the view when it changes.
    static var accent: Color { AppearanceModel.shared.accent.color }
    /// The accent as text or a glyph on a neutral glass button, shaded to 4.5:1 in light and dark mode (M9).
    static var accentLabel: Color {
        let accent = AppearanceModel.shared.accent
        return Color(light: accent.labelHex(dark: false), dark: accent.labelHex(dark: true))
    }
    /// The accent as a solid fill under white text (M9).
    static var accentFill: Color { Color(hex: AppearanceModel.shared.accent.fillHexUnderWhite) }
    /// The bar sliders' fill and track where the theme decides (the player bar, Settings; M9, D332): `BoldTrack`'s
    /// white over white 30 % in dark mode; in light mode, where white wouldn't show, black over the iPhone mini
    /// player's track (black 8 %).
    static let barFill = Color(light: 0x000000, dark: 0xFFFFFF)
    static let barTrack = Color(light: .black.withAlphaComponent(0.08), dark: .white.withAlphaComponent(0.3))
    static let green = Color(hex: 0x34C759)
    static let orange = Color(hex: 0xFF9500)
    static let serverGradient = LinearGradient(
        colors: [Color(hex: 0x6366F1), Color(hex: 0x8B5CF6)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
}

extension Color {
    init(light: UInt32, dark: UInt32) {
        self.init(light: NSColor(Color(hex: light)), dark: NSColor(Color(hex: dark)))
    }

    /// Nonisolated: SwiftUI may resolve the colour off the main thread (as on the iPhone).
    nonisolated init(light: NSColor, dark: NSColor) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        })
    }
}
