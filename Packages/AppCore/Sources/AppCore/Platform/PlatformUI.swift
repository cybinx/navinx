import SwiftUI
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

// M4: the few platform calls the shared views make, behind one API (the plan's shims, not forks).

extension Image {
    /// A decoded picture from `ArtworkCache` (`UIImage` on the iPhone, `NSImage` on the Mac).
    public init(platformImage image: PlatformImage) {
        #if os(iOS)
        self.init(uiImage: image)
        #else
        self.init(nsImage: image)
        #endif
    }
}

/// Whether this system has an SF Symbol of that name (the server's tab sends one).
public enum SystemSymbol {
    public static func exists(_ name: String) -> Bool {
        #if os(iOS)
        UIImage(systemName: name) != nil
        #else
        NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil
        #endif
    }
}

extension Color {
    /// The colour with its HSL hue turned by `degrees` (Flutter's `HSLColor.withHue`), in sRGB as the iPhone's
    /// `UIColor` worked it out before M4.
    public func shiftingHSLHue(by degrees: Double, in environment: EnvironmentValues) -> Color {
        guard degrees != 0 else { return self }
        let resolved = resolve(in: environment)
        let (h, s, l) = HSL.hsl(r: Double(resolved.red), g: Double(resolved.green), b: Double(resolved.blue))
        let hue = (h + degrees).truncatingRemainder(dividingBy: 360)
        let (r, g, b) = HSL.rgb(h: hue < 0 ? hue + 360 : hue, s: s, l: l)
        return Color(.sRGB, red: r, green: g, blue: b, opacity: Double(resolved.opacity))
    }
}

/// HSL from and to RGB (0…1), hue in degrees.
public nonisolated enum HSL {
    public static func hsl(r: Double, g: Double, b: Double) -> (h: Double, s: Double, l: Double) {
        let maxValue = max(r, g, b), minValue = min(r, g, b)
        let l = (maxValue + minValue) / 2
        let delta = maxValue - minValue
        guard delta > 0 else { return (0, 0, l) }
        let s = delta / (1 - abs(2 * l - 1))
        var h: Double
        switch maxValue {
        case r: h = 60 * ((g - b) / delta).truncatingRemainder(dividingBy: 6)
        case g: h = 60 * ((b - r) / delta + 2)
        default: h = 60 * ((r - g) / delta + 4)
        }
        if h < 0 { h += 360 }
        return (h, s, l)
    }

    public static func rgb(h: Double, s: Double, l: Double) -> (Double, Double, Double) {
        let c = (1 - abs(2 * l - 1)) * s
        let x = c * (1 - abs((h / 60).truncatingRemainder(dividingBy: 2) - 1))
        let m = l - c / 2
        let (r, g, b): (Double, Double, Double) = switch h {
        case ..<60: (c, x, 0)
        case ..<120: (x, c, 0)
        case ..<180: (0, c, x)
        case ..<240: (0, x, c)
        case ..<300: (x, 0, c)
        default: (c, 0, x)
        }
        return (r + m, g + m, b + m)
    }
}
