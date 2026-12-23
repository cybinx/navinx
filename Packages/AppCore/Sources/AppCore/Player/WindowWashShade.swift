import Foundation

/// The Mac's one cover background (M12, D343): the playing song's cover, blurred, behind the main window, the mini
/// player and the full player alike, darkened as the full player always was (`CoverLuminance.scrim`, the iPhone's
/// now playing). The texts over it are the dark style's, light on dark (D344). So that they read over any cover, the
/// blurred picture's highlights are held down once a song (`limited`): seen through the weakest part of the scrim,
/// no part of it is brighter than its own colour allows for the primary label at 7:1 and the secondary texts at
/// 4.5:1 (the page's contrast). Darker parts, most of most covers, stay exactly as the full player showed them; a
/// bright cover's highlights come out dimmer than M11's full player showed them (its hue kept).
public nonisolated enum WindowWashShade {
    /// A text on the wash: a colour at `alpha` over what is behind it (the system's labels are see-through whites).
    public struct Ink: Sendable {
        public let colour: UInt32
        public let alpha: Double
        public let minimum: Double
    }

    /// The system's primary label (white 85 %), `Palette.secondaryText` (dark) and the system's secondary label
    /// (white 55 %), each with the ratio it keeps over the brightest part of any cover.
    public static let inks: [Ink] = [
        Ink(colour: 0xFFFFFF, alpha: 0.85, minimum: 7),
        Ink(colour: 0xB3B3B3, alpha: 1, minimum: 4.5),
        Ink(colour: 0xFFFFFF, alpha: 0.55, minimum: 4.5),
    ]

    /// The share of a colour's ceiling where the limiter starts to bend: below it a pixel is left alone.
    static let knee = 0.7
    /// Kept under the ceiling for the rounding to 8 bits and the scaling's interpolation.
    static let margin = 0.96

    /// The scrim's black, top, 40 % down and bottom: the full player's.
    public static func stops(brightness: Double) -> (top: Double, middle: Double, bottom: Double) {
        CoverLuminance.scrim(brightness: brightness)
    }

    /// The scrim's weakest part, where the picture shows most.
    public static func weakest(brightness: Double) -> Double {
        let stops = stops(brightness: brightness)
        return min(stops.top, stops.middle, stops.bottom)
    }

    /// What is seen where black at `scrim` lies over `pixel`.
    public static func shaded(_ pixel: UInt32, scrim: Double) -> UInt32 {
        AccentContrast.mix(pixel, 0x000000, weight: scrim)
    }

    /// The contrast of `ink` over `background`.
    public static func ratio(_ ink: Ink, over background: UInt32) -> Double {
        AccentContrast.ratio(AccentContrast.mix(background, ink.colour, weight: ink.alpha), background)
    }

    /// `pixel` with its brightness held down, its hue kept, so that every ink reads over it through `scrim`; a
    /// pixel dark enough already comes back unchanged. The bend is soft (no edge where the limit starts).
    public static func limited(_ pixel: UInt32, scrim: Double) -> UInt32 {
        let keep = 1 - min(max(scrim, 0), 1)
        let source = channels(pixel)
        let seen = (linear(source.0 * keep), linear(source.1 * keep), linear(source.2 * keep))
        let brightness = luminance(seen)
        let peak = max(seen.0, seen.1, seen.2)
        guard brightness > 0, peak > 0 else { return pixel }
        // Brighter by this much and still read over: far enough under the limit to leave alone.
        let spare = 1 / (knee * margin)
        if spare * peak <= 1, reads(over: seen, scaled: spare) { return pixel }
        // The brightest this hue may be seen, as a scale of what's here.
        var low = 0.0
        var high = 1 / peak
        if reads(over: seen, scaled: high) {
            low = high
        } else {
            for _ in 0..<14 {
                let middle = (low + high) / 2
                if reads(over: seen, scaled: middle) { low = middle } else { high = middle }
            }
        }
        let ceiling = low * brightness * margin
        let start = knee * ceiling
        guard brightness > start else { return pixel }
        let room = ceiling - start
        let target = room > 0 ? start + room * (1 - exp(-(brightness - start) / room)) : ceiling
        let scale = target / brightness
        func channel(_ value: Double, _ original: Double) -> UInt32 {
            guard keep > 0 else { return UInt32((original * 255).rounded()) }
            return UInt32(min(encoded(value * scale) / keep, original) * 255)
        }
        return channel(seen.0, source.0) << 16 | channel(seen.1, source.1) << 8 | channel(seen.2, source.2)
    }

    /// Reduce Transparency's plain background: the cover's average colour as the wash would show it mid-window.
    public static func flat(average: UInt32, brightness: Double) -> UInt32 {
        shaded(limited(average, scrim: weakest(brightness: brightness)), scrim: stops(brightness: brightness).middle)
    }

    // MARK: The arithmetic (sRGB, 0…1)

    private static func channels(_ hex: UInt32) -> (Double, Double, Double) {
        (Double((hex >> 16) & 0xFF) / 255, Double((hex >> 8) & 0xFF) / 255, Double(hex & 0xFF) / 255)
    }

    private static func linear(_ value: Double) -> Double {
        value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }

    private static func encoded(_ value: Double) -> Double {
        let value = min(max(value, 0), 1)
        return value <= 0.0031308 ? value * 12.92 : 1.055 * pow(value, 1 / 2.4) - 0.055
    }

    private static func luminance(_ colour: (Double, Double, Double)) -> Double {
        0.2126 * colour.0 + 0.7152 * colour.1 + 0.0722 * colour.2
    }

    /// Whether every ink keeps its ratio over the linear colour `seen`, made `scale` times as bright.
    private static func reads(over seen: (Double, Double, Double), scaled scale: Double) -> Bool {
        let behind = (encoded(seen.0 * scale), encoded(seen.1 * scale), encoded(seen.2 * scale))
        let under = luminance(seen) * scale
        return inks.allSatisfy { ink in
            let colour = channels(ink.colour)
            let text = luminance((
                linear(colour.0 * ink.alpha + behind.0 * (1 - ink.alpha)),
                linear(colour.1 * ink.alpha + behind.1 * (1 - ink.alpha)),
                linear(colour.2 * ink.alpha + behind.2 * (1 - ink.alpha))
            ))
            return (text + 0.05) / (under + 0.05) >= ink.minimum
        }
    }
}
