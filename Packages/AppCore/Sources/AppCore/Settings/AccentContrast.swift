import Foundation

/// Readable accent text (M9: the text of Shuffle and Play was the same purple as its background).
/// WCAG's contrast ratio over sRGB hex colours, and an accent shaded (towards black on a light background, towards
/// white on a dark one) just far enough to reach 4.5:1. Pure, so every accent can be checked in a test.
public nonisolated enum AccentContrast {
    /// WCAG AA for body text.
    public static let minimum = 4.5

    /// The darkest light-mode backdrop an accent label sits on: the neutral glass capsule over a light page.
    public static let lightBackdrop: UInt32 = 0xE5E5EA
    /// The lightest dark-mode backdrop an accent label sits on: the neutral glass capsule over a dark page.
    public static let darkBackdrop: UInt32 = 0x2C2C2E

    /// Relative luminance (WCAG 2), 0 for black to 1 for white.
    public static func luminance(_ hex: UInt32) -> Double {
        func linear(_ channel: UInt32) -> Double {
            let value = Double(channel & 0xFF) / 255
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(hex >> 16) + 0.7152 * linear(hex >> 8) + 0.0722 * linear(hex)
    }

    /// The contrast ratio of two colours, 1 to 21, in either order.
    public static func ratio(_ first: UInt32, _ second: UInt32) -> Double {
        let (a, b) = (luminance(first), luminance(second))
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    /// `hex` mixed with black (on a light background) or white (on a dark one) in 1 % steps until it reads at
    /// `minimum` on `background`; unchanged when it already does.
    public static func readable(_ hex: UInt32, on background: UInt32, minimum: Double = minimum) -> UInt32 {
        let towards: UInt32 = luminance(background) > 0.18 ? 0x000000 : 0xFFFFFF
        for step in 0...100 {
            let shaded = mix(hex, towards, weight: Double(step) / 100)
            if ratio(shaded, background) >= minimum { return shaded }
        }
        return towards
    }

    static func mix(_ hex: UInt32, _ other: UInt32, weight: Double) -> UInt32 {
        [16, 8, 0].reduce(UInt32(0)) { result, shift in
            let a = Double((hex >> shift) & 0xFF), b = Double((other >> shift) & 0xFF)
            return result | (UInt32((a * (1 - weight) + b * weight).rounded()) << shift)
        }
    }
}

extension AppearanceModel.Accent {
    /// The accent as text or a glyph on a neutral (untinted) glass button, in light or dark mode.
    public nonisolated func labelHex(dark: Bool) -> UInt32 {
        AccentContrast.readable(hex, on: dark ? AccentContrast.darkBackdrop : AccentContrast.lightBackdrop)
    }

    /// The accent as a solid fill under white text (a prominent button), in both modes.
    public nonisolated var fillHexUnderWhite: UInt32 {
        AccentContrast.readable(hex, on: 0xFFFFFF)
    }
}
