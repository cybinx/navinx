import AppCore
import AppKit
import CoreImage
import PlaybackKit
import SubsonicKit
import SwiftUI

/// The playing song's wash for a window (M12, D343): made by the window's background (`WindowWash`), drawn by it
/// and by the full player's (`WashLayers`), so both show the same picture at the same moment.
@MainActor @Observable
final class WashFeed {
    var picture: WashPicture?
}

/// The one cover background (M12, D343): the playing song's cover, blurred and darkened **as the full player's**
/// (the iPhone's now playing: the blur, the saturation, the scrim from the cover's brightness), behind the whole
/// main window while a song is there, and behind the mini player. The full player draws the very same thing from
/// the same `WashFeed` (`WashLayers`), filling the same frame, so opening it changes nothing behind: only the cover,
/// the controls, the lyrics and the level bars arrive. Still: made once a song (`WashPicture`), never per frame; a
/// new song's fades in over the old. Nothing playing: the plain page colour, light or dark; a song with no cover:
/// the dark page (the window is dark-styled while a song is there, D344). Reduce Transparency: the cover's average
/// colour as the wash would show it, flat. Reduce Motion: no fade.
struct WindowWash: View {
    /// Whether a song is there (the bar shows); the pages drop their own background while it is.
    let isShown: Bool
    /// The background with nothing to show: the page colour, or the mini player's window colour.
    var plain: Color = Palette.background
    let feed: WashFeed

    @Environment(PlayerModel.self) private var player
    @Environment(AccountModel.self) private var account

    private struct CoverKey: Hashable {
        var coverArt: String?
        var isOnline: Bool
        /// The cover came after the server's stand-in for it (N110).
        var arrivals: Int
    }

    var body: some View {
        WashLayers(isShown: isShown, plain: plain, feed: feed)
            .task(id: CoverKey(
                coverArt: isShown ? player.currentSong?.coverArt : nil,
                isOnline: account.client != nil,
                arrivals: CoverArrivals.shared.count(player.currentSong?.coverArt)
            )) {
                await load()
            }
    }

    private func load() async {
        let coverArt = isShown ? player.currentSong?.coverArt : nil
        let made = await WashPicture.load(coverArt: coverArt, client: account.client)
        guard !Task.isCancelled else { return }
        feed.picture = made
        #if DEBUG
        WashCheck.lastPicture = made
        #endif
    }
}

/// The wash as drawn: the plain colour, and over it the feed's picture, the full player's backdrop (black, the
/// blurred cover, the scrim darker toward the bottom). The window's background and the full player's are both this,
/// over the whole window. The full player puts its level bars in `underScrim`, between the cover and the scrim, so
/// they are muted with the cover (M12 part 2, D349); the window's has nothing there.
struct WashLayers<UnderScrim: View>: View {
    var isShown = true
    var plain: Color = Palette.background
    let feed: WashFeed
    /// The full player's takes the clicks, so none reach the pages under it; the window's lets them through.
    var takesClicks = false
    @ViewBuilder var underScrim: () -> UnderScrim

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let picture = feed.picture
        ZStack {
            plain
            if isShown, let picture {
                wash(picture)
                    .id(picture.id)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.7), value: picture?.id)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.4), value: isShown)
        .ignoresSafeArea()
        .allowsHitTesting(takesClicks)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func wash(_ picture: WashPicture) -> some View {
        if reduceTransparency {
            ZStack {
                Color(hex: picture.flat)
                underScrim()
            }
        } else {
            ZStack {
                Color.black
                Color.clear
                    .overlay {
                        Image(decorative: picture.image, scale: 1)
                            .resizable()
                            .interpolation(.high)
                            .scaledToFill()
                    }
                    .clipped()
                underScrim()
                LinearGradient(
                    stops: [
                        .init(color: .black.opacity(picture.scrim.top), location: 0),
                        .init(color: .black.opacity(picture.scrim.middle), location: 0.4),
                        .init(color: .black.opacity(picture.scrim.bottom), location: 1),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
        }
    }
}

extension WashLayers where UnderScrim == EmptyView {
    init(isShown: Bool = true, plain: Color = Palette.background, feed: WashFeed, takesClicks: Bool = false) {
        self.init(isShown: isShown, plain: plain, feed: feed, takesClicks: takesClicks) { EmptyView() }
    }
}

/// A song's wash, made once: the cover blurred and saturated at 128 pixels (D347) with its highlights held down for the
/// window's texts (`WindowWashShade`), the scrim that goes over it (from the cover's brightness, as the iPhone's
/// now playing works it out), and Reduce Transparency's flat colour.
struct WashPicture: @unchecked Sendable {
    let id = UUID()
    let image: CGImage
    /// The scrim's black, top, 40 % down and bottom.
    let scrim: (top: Double, middle: Double, bottom: Double)
    let flat: UInt32
    /// The held-down picture's average colour (the full player's level bars take their colour from it).
    let average: UInt32
    /// How many of its pixels the limiter changed (the check's).
    let heldDown: Int

    nonisolated static let side = 128
    /// The blur's sigma in the picture's pixels (M11's 9 of 96, the iPhone's look, until D347).
    nonisolated static let blur: Double = 2.5
    /// The cover's copy it is made from (M11 used a 64-pixel one).
    nonisolated static let sourcePixels = 128

    @MainActor private static var memory: [(URL, WashPicture)] = []

    /// The song's picture: from memory, else made from the 128-pixel cover off the main actor (once a song for the
    /// main window, the mini player and the full player's bars). Nil with no cover.
    @MainActor static func load(coverArt: String?, client: SubsonicClient?) async -> WashPicture? {
        guard let coverArt, let url = NowPlayingCovers.url(for: coverArt, client: client) else { return nil }
        if let known = cached(url) { return known }
        guard let tiny = await ArtworkCache.shared.image(url: url, maxPixel: Self.sourcePixels),
              let source = tiny.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let made = await Task.detached(priority: .utility) { WashPicture.make(from: source) }.value
        if let made {
            // The server's stand-in for the cover isn't kept, so the cover's own wash replaces it (N110).
            if !ArtworkCache.shared.isStandIn(url: url) { keep(made, for: url) }
            #if DEBUG
            WashCheck.madePictures += 1
            #endif
        }
        return made
    }

    @MainActor static func cached(_ url: URL) -> WashPicture? {
        memory.first { $0.0 == url }?.1
    }

    @MainActor static func keep(_ picture: WashPicture, for url: URL) {
        memory.removeAll { $0.0 == url }
        memory.append((url, picture))
        if memory.count > 8 { memory.removeFirst() }
    }

    /// The cover at 128 pixels (from a 128-pixel copy), saturated as the iPhone's (1.35) and blurred **lightly**
    /// (sigma 2.5, about 2 % of the picture; M11 blurred a 64-pixel copy at sigma 9 of 96, about 9 %: M12, D347, the
    /// owner wanted the cover's shapes recognisable); the texts' contrast is kept by holding the highlights down
    /// (`WindowWashShade`), not by more blur.
    nonisolated static func make(from source: CGImage) -> WashPicture? {
        let side = CGFloat(Self.side)
        let input = CIImage(cgImage: source)
        guard input.extent.width > 0, input.extent.height > 0 else { return nil }
        let scaled = input.transformed(by: CGAffineTransform(
            scaleX: side / input.extent.width, y: side / input.extent.height
        ))
        let frame = CGRect(x: 0, y: 0, width: side, height: side)
        let blurred = scaled.clampedToExtent()
            .applyingGaussianBlur(sigma: Self.blur)
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.35])
            .cropped(to: frame)
        let context = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB) as Any])
        var pixels = [UInt8](repeating: 0, count: Self.side * Self.side * 4)
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        context.render(blurred, toBitmap: &pixels, rowBytes: Self.side * 4, bounds: frame, format: .RGBA8, colorSpace: space)
        // The scrim is the full player's, from the cover's brightness; the highlights are held down under its
        // weakest part so the window's texts read anywhere (D343).
        let brightness = CoverLuminance.estimate(image: source) ?? CoverLuminance.unknown
        let weakest = WindowWashShade.weakest(brightness: brightness)
        var sums = (0, 0, 0)
        var heldDown = 0
        for start in stride(from: 0, to: pixels.count, by: 4) {
            let hex = UInt32(pixels[start]) << 16 | UInt32(pixels[start + 1]) << 8 | UInt32(pixels[start + 2])
            let held = WindowWashShade.limited(hex, scrim: weakest)
            if held != hex {
                heldDown += 1
                pixels[start] = UInt8(held >> 16 & 0xFF)
                pixels[start + 1] = UInt8(held >> 8 & 0xFF)
                pixels[start + 2] = UInt8(held & 0xFF)
            }
            sums.0 += Int(pixels[start])
            sums.1 += Int(pixels[start + 1])
            sums.2 += Int(pixels[start + 2])
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(
                  width: Self.side, height: Self.side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: Self.side * 4,
                  space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
              ) else { return nil }
        let count = pixels.count / 4
        let average = UInt32(sums.0 / count) << 16 | UInt32(sums.1 / count) << 8 | UInt32(sums.2 / count)
        return WashPicture(
            image: image,
            scrim: WindowWashShade.stops(brightness: brightness),
            flat: WindowWashShade.flat(average: average, brightness: brightness),
            average: average,
            heldDown: heldDown
        )
    }
}

extension View {
    /// The window dark-styled while `isDark` (a song is in the bar), the app's theme otherwise (M12, D344): the
    /// cover background is dark whatever the Mac's appearance, so the toolbar, the sidebar, the pages and the bar
    /// take the dark style's light texts over it. SwiftUI's own preference for the window (it sets the window's
    /// appearance and takes it back; the app's theme stays on `NSApp`).
    func windowDarkStyle(_ isDark: Bool) -> some View {
        preferredColorScheme(isDark ? .dark : nil)
    }
}

extension EnvironmentValues {
    /// Whether the window's wash lies behind the pages (M11): they leave out their own background while it does.
    @Entry var windowWashShown = false
    /// Whether the small level bars hold still: under the full player nobody sees them (M12, D346).
    @Entry var levelBarsPaused = false
}

extension View {
    /// A page's background: the page colour, or nothing while the window's wash is behind it (M11). A bar pinned
    /// over a page's scrolling content (`bar`) takes the system's bar material over the wash instead.
    func pageBackground(bar: Bool = false) -> some View {
        modifier(PageBackground(isBar: bar))
    }
}

private struct PageBackground: ViewModifier {
    let isBar: Bool
    @Environment(\.windowWashShown) private var washShown

    func body(content: Content) -> some View {
        if washShown {
            content.background(isBar ? AnyShapeStyle(.bar) : AnyShapeStyle(.clear))
        } else {
            content.background(Palette.background)
        }
    }
}
