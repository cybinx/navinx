import CoreGraphics
import Foundation

// Now playing's pure logic that both apps draw with (moved from the iPhone's `NowPlayingLogic.swift` in M5,
// unchanged but `public`): the times, the scrubber's drag and the backdrop's brightness.

/// Flutter `_formatDuration`: `03:21`, or `1:03:21` from an hour up.
public nonisolated enum PlayerTime {
    public static func format(_ seconds: TimeInterval) -> String {
        let whole = Int(seconds.isFinite ? max(seconds, 0) : 0)
        let (hours, minutes, rest) = (whole / 3600, whole / 60 % 60, whole % 60)
        let tail = String(format: "%02d:%02d", minutes, rest)
        return hours > 0 ? "\(hours):\(tail)" : tail
    }

    /// Time left, as the scrubber's right-hand label shows it.
    public static func remaining(position: TimeInterval, duration: TimeInterval) -> String {
        "-" + format(max(duration - position, 0))
    }
}

/// The scrubber's drag (Flutter `PlaybackProgressSlider`): the time it shows while a finger is on it,
/// and the song the drag began on, so a drag held across the next song's start seeks nothing.
public nonisolated struct ScrubDrag: Equatable, Sendable {
    /// Where the finger is, in seconds; nil when the bar shows the song's own place.
    public private(set) var position: TimeInterval?
    public private(set) var songID: String?
    public private(set) var isDragging = false

    public init() {}

    /// The finger moved to `position`, on the song `song` playing now.
    public mutating func move(to position: TimeInterval, song: String?) {
        if !isDragging {
            isDragging = true
            songID = song
        }
        guard songID == song else { return }
        self.position = position
    }

    /// The finger lifted at `position`: where to seek, or nil when the song changed under it.
    public mutating func end(at position: TimeInterval, song: String?) -> TimeInterval? {
        let isSameSong = !isDragging || songID == song
        self = ScrubDrag()
        return isSameSong ? position : nil
    }

    /// Another gesture took the touch over (a swipe to the lyrics, the page's drag down): no seek,
    /// and the bar and both times follow the song again.
    public mutating func cancel() {
        self = ScrubDrag()
    }

    /// A new song started: its own place shows, while a drag still held seeks nothing on it.
    public mutating func songChanged() {
        position = nil
    }
}

/// How bright the blurred cover behind the player will be (Flutter `_artworkBrightness`): the
/// dominant colour pulled up by the brightest one, so a small bright area such as a sun still
/// darkens the scrim. Flutter gets the colours from `palette_generator`; this groups the pixels of
/// a tiny decode instead (no third-party packages, D5).
public nonisolated enum CoverLuminance {
    /// Flutter's value until the cover is known.
    public static let unknown = 0.2

    /// Bright areas smaller than this share of the cover are noise, not a colour of it.
    private static let minimumShare = 0.02

    /// The estimate for RGBA pixels, or nil if there are none.
    public static func estimate(rgba: [UInt8]) -> Double? {
        var groups: [Int: (count: Int, red: Int, green: Int, blue: Int)] = [:]
        for start in stride(from: 0, to: rgba.count - 3, by: 4) {
            let (red, green, blue) = (Int(rgba[start]), Int(rgba[start + 1]), Int(rgba[start + 2]))
            let key = (red >> 5) << 6 | (green >> 5) << 3 | (blue >> 5)
            var group = groups[key] ?? (0, 0, 0, 0)
            group.count += 1
            group.red += red
            group.green += green
            group.blue += blue
            groups[key] = group
        }
        guard let dominant = groups.values.max(by: { $0.count < $1.count }) else { return nil }
        let total = groups.values.reduce(0) { $0 + $1.count }
        let luminance: ((count: Int, red: Int, green: Int, blue: Int)) -> Double = { group in
            let count = Double(group.count) * 255
            return relativeLuminance(
                red: Double(group.red) / count,
                green: Double(group.green) / count,
                blue: Double(group.blue) / count
            )
        }
        let brightest = groups.values
            .filter { Double($0.count) / Double(total) >= minimumShare }
            .map(luminance)
            .max() ?? luminance(dominant)
        return 0.6 * luminance(dominant) + 0.4 * max(brightest, luminance(dominant))
    }

    public static func estimate(image: CGImage) -> Double? {
        let side = 16
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: side,
                height: side,
                bitsPerComponent: 8,
                bytesPerRow: side * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        return drawn ? estimate(rgba: pixels) : nil
    }

    /// Flutter's scrim over the blurred cover, top, 40 % down and bottom: black at these strengths.
    public static func scrim(brightness: Double) -> (top: Double, middle: Double, bottom: Double) {
        let level = min(max(brightness, 0), 1)
        return (0.30 + 0.25 * level, 0.22 + 0.36 * level, 0.58 + 0.24 * level)
    }

    /// Flutter's `Color.computeLuminance`.
    public static func relativeLuminance(red: Double, green: Double, blue: Double) -> Double {
        func linear(_ value: Double) -> Double {
            value <= 0.03928 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }
}
