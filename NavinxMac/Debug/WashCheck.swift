#if DEBUG
import AppCore
import AppKit
import PlaybackKit
import SubsonicKit
import SwiftUI

/// M11's and M12's one check (debug builds only): `-WashCheck` takes the song already in the bar (the restored queue;
/// it plays nothing), then (1) the window's cover background: the picture made, its scrim, the window's dark style,
/// the views that could hide it, and the window drawn in-process (`cacheDisplay`) sampled; (2) the mini player's;
/// (3) the full player over the same background: the same points sampled with it open (its own content hidden for
/// the sample) and compared; (4) the level bars: the layers Core Animation moves, with the app's meter, then with a
/// stand-in meter and clock running for a CPU reading (the app's own, by `getrusage`), held while the window is
/// minimised; (5) the small bars in a view of their own: the loop, real levels, held. Counts and colours only, never
/// a name. Writes: none.
@MainActor
enum WashCheck {
    static var isAsked: Bool { ProcessInfo.processInfo.arguments.contains("-WashCheck") }

    /// Wash pictures made (each a song's blur, once).
    static var madePictures = 0
    /// The last picture a window's wash took.
    static var lastPicture: WashPicture?
    /// The level bars' hand-overs to Core Animation, and their SwiftUI bodies run.
    static var handOvers = 0
    static var barBodies = 0
    /// A meter with levels for the check's second half.
    static var standInMeter: LevelMeter?
    /// A song's place that moves without music, from when it was set.
    static var standInStart: CFTimeInterval?
    static var standInPlace: TimeInterval? { standInStart.map { CACurrentMediaTime() - $0 } }
    /// Runs the background bars without music (the CPU reading).
    static var runsWithoutMusic = false

    /// What the check turns in a window as it runs.
    @MainActor @Observable
    final class Switches {
        /// As if nothing played: the window's own style given back.
        var plainStyle = false
    }

    static let switches = Switches()

    struct Window {
        let player: PlayerModel
        let account: AccountModel
        let panes: PlayerPanes
        let meter: LevelMeter?
        let openWindow: OpenWindowAction
        let mainWindow: () -> NSWindow?
    }

    private static var hasRun = false
    private static var hasSaidCapture = false

    static func note(_ line: String) {
        print("WashCheck \(line)")
        fflush(stdout)
    }

    static func runIfAsked(_ window: Window) async {
        guard isAsked, !hasRun else { return }
        hasRun = true
        for _ in 0..<60 where window.player.currentSong == nil {
            try? await Task.sleep(for: .milliseconds(500))
        }
        Task { await run(window) }
    }

    private static func wait(_ seconds: Double) async {
        try? await Task.sleep(for: .seconds(seconds))
    }

    /// The app's own CPU seconds so far (user and system).
    private static var cpuSeconds: Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return Double(usage.ru_utime.tv_sec) + Double(usage.ru_utime.tv_usec) / 1_000_000
            + Double(usage.ru_stime.tv_sec) + Double(usage.ru_stime.tv_usec) / 1_000_000
    }

    /// The app's CPU over `seconds`, as a share of one core.
    private static func cpu(over seconds: Double) async -> String {
        let before = cpuSeconds
        let start = CACurrentMediaTime()
        await wait(seconds)
        return String(format: "%.1f %%", (cpuSeconds - before) / (CACurrentMediaTime() - start) * 100)
    }

    private static func find<V: NSView>(_ type: V.Type, in root: NSView?) -> [V] {
        guard let root else { return [] }
        var found = (root as? V).map { [$0] } ?? []
        found += root.subviews.flatMap { find(type, in: $0) }
        return found
    }

    private static func run(_ window: Window) async {
        guard let song = window.player.currentSong else { return note("no song in the bar: stopped") }
        note("song in the bar, cover \(song.coverArt != nil), playing \(window.player.isPlaying), state \(window.account.state)")
        // A window nobody can see isn't animated (the wash's fade-in would wait): in front, without taking the keys.
        note("window seen at launch \(window.mainWindow()?.occlusionState.contains(.visible) ?? false)")
        // Floating for the check's minute: another window over it would hold the bars still (as they should).
        window.mainWindow()?.level = .floating
        window.mainWindow()?.orderFrontRegardless()
        await wait(5)
        note("window seen now \(window.mainWindow()?.occlusionState.contains(.visible) ?? false)")
        note("wash pictures made \(madePictures)")
        if let picture = lastPicture {
            note(String(
                format: "scrim top %.2f middle %.2f bottom %.2f; pixels held down %d of %d",
                picture.scrim.top, picture.scrim.middle, picture.scrim.bottom, picture.heldDown, WashPicture.side * WashPicture.side
            ))
        }
        guard let main = window.mainWindow(), let content = main.contentView else { return note("no main window") }
        note("window \(Int(content.bounds.width))x\(Int(content.bounds.height)), its own style \(main.appearance?.name.rawValue ?? "none"), drawn as \(content.effectiveAppearance.name.rawValue), the app's \(NSApp.appearance?.name.rawValue ?? "the system's")")
        describe(content)
        sample(content, regions: [("sidebar", [0.04, 0.12], 0.15...0.8)])
        let closed = grid(content)
        report("page, the full player closed", closed)
        map("closed", content)
        await wait(2)
        note("idle window with the wash: the app's CPU \(await cpu(over: 6))")
        switches.plainStyle = true
        await wait(1.5)
        note("as if nothing played: its own style \(main.appearance?.name.rawValue ?? "none"), drawn as \(content.effectiveAppearance.name.rawValue)")
        switches.plainStyle = false
        await wait(1.5)
        note("with the song again: its own style \(main.appearance?.name.rawValue ?? "none"), the frame's \(content.superview?.effectiveAppearance.name.rawValue ?? "?")")

        // The mini player's window: its wash, sampled under the cover (the lyrics or queue, if open).
        let before = Set(NSApp.windows.map(ObjectIdentifier.init))
        window.openWindow(id: MiniPlayerWindow.id)
        await wait(3)
        if let mini = NSApp.windows.first(where: { !before.contains(ObjectIdentifier($0)) && $0.title == "Mini Player" }),
           let content = mini.contentView {
            let expansion = UserDefaults.standard.string(forKey: MiniPlayerWindow.expansionKey) ?? ""
            note("mini player \(Int(content.bounds.width))x\(Int(content.bounds.height)), expansion \(expansion.isEmpty ? "none" : expansion), its own style \(mini.appearance?.name.rawValue ?? "none"), pictures made so far \(madePictures)")
            sample(content, regions: [("under the cover", [0.2, 0.5, 0.8], 0.0...0.15)])
            mini.close()
        } else {
            note("mini player window not found (already open, or not made)")
        }

        // The full player over the same background: its own content hidden for the sample, the same points.
        hidesPlayerContent = true
        window.panes.showsFullPlayer = true
        await wait(2)
        let open = grid(content)
        report("the same points, the full player open (its content hidden)", open)
        map("background", content)
        let same = zip(closed, open).filter { AccentContrast.ratio($0, $1) < 1.03 }.count
        note("background the same at \(same) of \(closed.count) points (the others lie under a page's text or art when closed); pictures made \(madePictures)")
        sample(content, regions: [("sidebar, the full player open", [0.04, 0.12], 0.15...0.8)])
        hidesPlayerContent = false
        window.panes.showsFullPlayer = false
        await wait(1)

        // The level bars with the app's meter (the address in use decides), paused: held, nothing moving.
        barBodies = 0
        window.panes.showsFullPlayer = true
        await wait(3)
        let real = window.meter?.sample(songID: song.id, at: window.player.playbackTime, date: .distantFuture) != nil
        if let bars = find(LevelGlowView.self, in: content).first {
            let reading = bars.checkReading
            note("full player, the app's meter (levels for this song \(real)), paused: bars shown \(reading.isShown), columns moving \(reading.moving), heights \(reading.heights)")
        } else {
            note("no bars view in the full player")
        }
        note("full player open, bars held: the app's CPU \(await cpu(over: 6))")

        // A stand-in meter and clock: the bars moving as if a song played.
        let frameCount = 1800
        var bytes: [UInt8] = Array("NXLV".utf8) + [1, 3, 30, 0]
        bytes += [UInt8(frameCount & 0xFF), UInt8(frameCount >> 8), 0, 0]
        for index in 0..<frameCount {
            let beat = Double(index) / 30
            let bass = UInt8(40 + 200 * abs(sin(beat * 2.1)))
            let middle = UInt8(30 + 150 * abs(sin(beat * 3.3 + 1)))
            let treble = UInt8(20 + 110 * abs(sin(beat * 5.7 + 2)))
            bytes += [bass, middle, treble]
        }
        let data = Data(bytes)
        let standIn = LevelMeter(folder: nil) { _ in .levels(data) }
        standIn.preload([song.id])
        await wait(1)
        standInMeter = standIn
        standInStart = CACurrentMediaTime()
        runsWithoutMusic = true
        // Opened again so the view reads the flag; in front, as another window over it would hold the bars still.
        window.panes.showsFullPlayer = false
        main.orderFrontRegardless()
        await wait(1)
        window.panes.showsFullPlayer = true
        await wait(3)
        handOvers = 0
        barBodies = 0
        let bars = find(LevelGlowView.self, in: content).first
        let first = bars?.checkReading
        note("BARS RUNNING for 20 s (pid \(ProcessInfo.processInfo.processIdentifier)), window seen \(main.occlusionState.contains(.visible))")
        let running = await cpu(over: 20)
        let second = bars?.checkReading
        note("window seen after the run \(main.occlusionState.contains(.visible))")
        map("player", content)
        note("bars running: shown \(second?.isShown ?? false), columns moving \(second?.moving ?? 0) of \(LevelGlowView.perSide * 2), heights \(first?.heights ?? []) then \(second?.heights ?? []); hand-overs \(handOvers) in 20 s, SwiftUI bodies run \(barBodies); the app's CPU \(running)")

        // Minimised: nobody sees it, so nothing is handed over and nothing moves.
        main.miniaturize(nil)
        await wait(3)
        handOvers = 0
        await wait(3)
        let hidden = bars?.checkReading
        note("minimised (window seen \(main.occlusionState.contains(.visible))): columns moving \(hidden?.moving ?? -1), hand-overs \(handOvers) in 3 s")
        main.deminiaturize(nil)
        await wait(3)
        note("back (window seen \(main.occlusionState.contains(.visible))): columns moving \(bars?.checkReading.moving ?? -1)")
        // Nothing playing (the levels still there): the bars settle and stay still, no idle motion (D348).
        runsWithoutMusic = false
        window.panes.showsFullPlayer = false
        await wait(1)
        window.panes.showsFullPlayer = true
        await wait(2)
        let still = find(LevelGlowView.self, in: content).first
        let settled = still?.checkReading
        handOvers = 0
        await wait(3)
        let after = still?.checkReading
        note("nothing playing: columns moving \(after?.moving ?? -1), heights \(settled?.heights ?? []) then \(after?.heights ?? []) (\((settled?.heights ?? []) == (after?.heights ?? []) ? "still" : "MOVED")), hand-overs \(handOvers) in 3 s")
        window.panes.showsFullPlayer = false
        await wait(2)

        // The small bars, in a view of their own over the window's corner: real levels, the loop, held.
        func small(paused: Bool) -> NSView {
            let host = NSHostingView(rootView: LevelBars(color: .white, isPlaying: true)
                .environment(window.player)
                .environment(\.levelBarsPaused, paused))
            host.frame = CGRect(x: 4, y: 4, width: 13, height: 16)
            content.addSubview(host)
            return host
        }
        var host = small(paused: false)
        await wait(2)
        var reading = find(LevelBarsView.self, in: host).first?.checkReading
        note("small bars, a meter with levels: moving \(reading?.moving ?? -1) of 3, on the loop \(reading?.looping ?? -1)")
        standInMeter = LevelMeter(folder: nil) { _ in .unavailable }
        await wait(2)
        reading = find(LevelBarsView.self, in: host).first?.checkReading
        note("small bars, no levels: moving \(reading?.moving ?? -1) of 3, on the loop \(reading?.looping ?? -1)")
        host.removeFromSuperview()
        host = small(paused: true)
        await wait(2)
        reading = find(LevelBarsView.self, in: host).first?.checkReading
        note("small bars under the full player (held): moving \(reading?.moving ?? -1)")
        host.removeFromSuperview()
        standInMeter = nil
        standInStart = nil
        note("done")
    }

    /// Hides the full player's own content and bars for a sample of the background alone.
    static var hidesPlayerContent = false

    /// With `-WashMap`: the window as drawn in-process, one colour for every 5 points, printed (the sandbox keeps
    /// the app from writing a picture where the check could read it), for the builder's own look.
    private static func map(_ label: String, _ root: NSView) {
        guard ProcessInfo.processInfo.arguments.contains("-WashMap"), let rep = drawn(root) else { return }
        let cell = 5.0
        let (columns, rows) = (Int(root.bounds.width / cell), Int(root.bounds.height / cell))
        print("WASHMAP \(label) \(columns) \(rows)")
        for row in 0..<rows {
            var line = ""
            for column in 0..<columns {
                let hex = colour(rep, x: (Double(column) + 0.5) / Double(columns), y: 1 - (Double(row) + 0.5) / Double(rows)) ?? 0
                line += String(format: "%06X", hex)
            }
            print(line)
        }
        print("WASHMAPEND")
        fflush(stdout)
    }

    /// The views between the wash and the pages that could draw over it.
    private static func describe(_ root: NSView) {
        var effects: [String] = []
        var scrolls = (count: 0, drawing: 0)
        var tables = (count: 0, alternating: 0, opaque: 0)
        func walk(_ view: NSView) {
            if let effect = view as? NSVisualEffectView, !effect.isHidden, effect.frame.width > 100 {
                effects.append("\(Int(effect.frame.width))x\(Int(effect.frame.height)) blending \(effect.blendingMode == .behindWindow ? "behind" : "within") material \(effect.material.rawValue)")
            }
            if String(describing: type(of: view)).contains("Glass"), view.frame.width > 100 {
                effects.append("glass \(type(of: view)) \(Int(view.frame.width))x\(Int(view.frame.height))")
            }
            if let scroll = view as? NSScrollView {
                scrolls.count += 1
                if scroll.drawsBackground, scroll.backgroundColor.alphaComponent > 0 { scrolls.drawing += 1 }
            }
            if let table = view as? NSTableView {
                tables.count += 1
                if table.usesAlternatingRowBackgroundColors { tables.alternating += 1 }
                if table.backgroundColor.alphaComponent > 0, table.backgroundColor != .clear { tables.opaque += 1 }
            }
            view.subviews.forEach(walk)
        }
        walk(root)
        note("effect views: \(effects.isEmpty ? "none" : effects.joined(separator: "; "))")
        note("scroll views \(scrolls.count), drawing a background \(scrolls.drawing); tables \(tables.count), alternating \(tables.alternating), with a background colour \(tables.opaque)")
    }

    /// The window as the window server shows it (an app may take its own windows without Screen Recording), else
    /// drawn in-process (`cacheDisplay`: no glass, and a fade can be caught half way).
    private static func drawn(_ root: NSView) -> NSBitmapImageRep? {
        typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        if let window = root.window, let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") {
            let capture = unsafeBitCast(symbol, to: Capture.self)
            // This window only (including it), its frame's shadow left out.
            if let image = capture(.null, 1 << 3, UInt32(window.windowNumber), 1 << 0)?.takeRetainedValue(), image.width > 1 {
                if !hasSaidCapture { hasSaidCapture = true; note("samples from the window server's picture, \(image.width)x\(image.height)") }
                return NSBitmapImageRep(cgImage: image)
            }
        }
        if !hasSaidCapture { hasSaidCapture = true; note("samples drawn in-process (no window picture)") }
        guard let rep = root.bitmapImageRepForCachingDisplay(in: root.bounds) else { return nil }
        root.cacheDisplay(in: root.bounds, to: rep)
        return rep
    }

    private static func colour(_ rep: NSBitmapImageRep, x: Double, y: Double) -> UInt32? {
        let px = Int(Double(rep.pixelsWide) * x), py = min(Int(Double(rep.pixelsHigh) * (1 - y)), rep.pixelsHigh - 1)
        guard let colour = rep.colorAt(x: px, y: py)?.usingColorSpace(.sRGB) else { return nil }
        return UInt32(colour.redComponent * 255) << 16 | UInt32(colour.greenComponent * 255) << 8 | UInt32(colour.blueComponent * 255)
    }

    /// The page's area drawn in-process, a grid of points (`y` from the bottom).
    private static func grid(_ root: NSView) -> [UInt32] {
        guard let rep = drawn(root) else { return [] }
        var colours: [UInt32] = []
        for x in [0.3, 0.42, 0.54, 0.66, 0.78, 0.9, 0.97] {
            for y in stride(from: 0.14, through: 0.86, by: 0.04) {
                colours.append(colour(rep, x: x, y: y) ?? 0)
            }
        }
        return colours
    }

    private static func report(_ label: String, _ colours: [UInt32]) {
        let dark = colours.filter { AccentContrast.luminance($0) < 0.2 }.count
        let brightest = colours.map(AccentContrast.luminance).max() ?? 0
        note("\(label): \(colours.count) points, \(Set(colours).count) colours, \(dark) dark, brightest luminance \(String(format: "%.3f", brightest)), e.g. \(colours.prefix(3).map { String(format: "%06X", $0) })")
    }

    /// `ys` run from the bottom (the bitmap's rows from the top: flipped in `colour`).
    private static func sample(_ root: NSView, regions: [(String, [Double], ClosedRange<Double>)]) {
        guard let rep = drawn(root) else { return note("no bitmap") }
        for (label, xs, ys) in regions {
            var colours: [UInt32] = []
            for x in xs {
                for y in stride(from: ys.lowerBound, through: ys.upperBound, by: 0.03) {
                    if let colour = colour(rep, x: x, y: y) { colours.append(colour) }
                }
            }
            let brightest = colours.map(AccentContrast.luminance).max() ?? 0
            note("\(label): \(colours.count) samples, \(Set(colours).count) colours, brightest luminance \(String(format: "%.3f", brightest)), e.g. \(Array(Set(colours)).prefix(3).map { String(format: "%06X", $0) })")
        }
    }
}
#endif
