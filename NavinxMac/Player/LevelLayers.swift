import AppCore
import AppKit
import PlaybackKit
import QuartzCore
import SubsonicKit
import SwiftUI

// The Mac's level bars, drawn by Core Animation (M12, D345, D346): the full player's background bars
// (`BackdropLevels`) and the small bars beside the playing song (`LevelBars`). Both are plain layers in a small
// AppKit view; their heights are handed to Core Animation as keyframes for the next two seconds (`LevelPacer`), so
// they move in the render server. Nothing in SwiftUI changes per frame: a `TimelineView` here had the whole window
// laid out 30 times a second (the full player's 8–10 % CPU, M11).

/// What the level bars show now.
enum LevelPace {
    /// No levels for the song: the full player's bars hide; the small ones run their made-up loop while `isMoving`.
    case missing(isMoving: Bool)
    /// The song's levels held still, a column each: paused, a stall, a window nobody sees.
    case held([Float])
    /// The song's levels from `start` (Core Animation's clock) on: for each column a value every `step` seconds,
    /// and how far the small bars have blended from their loop into them at each.
    case moving(columns: [[Float]], blend: [Float], step: TimeInterval, start: CFTimeInterval)
}

/// The level bars' clockwork: reads the playing song's levels ahead (`LevelMeter`, the song's real levels) and hands
/// them over as keyframes, a column each, eased (`LevelColumns`). It wakes twice a second, only to see whether the
/// song's place is where the keyframes thought (a seek, a stall) and to hand over the next ones; and only while its
/// view is in a window somebody can see (`NSWindow.occlusionState`: not hidden, minimised or fully covered).
@MainActor
final class LevelPacer {
    static let step: TimeInterval = 1.0 / 30
    /// How far ahead a hand-over reaches, and how long before its end the next one is made.
    static let reach: TimeInterval = 2
    static let renewal: TimeInterval = 1
    static let tick: TimeInterval = 0.5
    /// How far the song's place may be from where the keyframes thought before they're made again (a seek).
    static let slack: TimeInterval = 0.12

    private enum State { case missing, held, moving }

    private struct Plan {
        let start: CFTimeInterval
        let place: TimeInterval
        let speed: Double
        let columns: [[Float]]
    }

    let columnCount: Int
    /// Each next column reads the song this much earlier: a small ripple outward from the bass.
    let lag: TimeInterval
    /// Whether it keeps looking for the song's levels while nothing moves (the full player's bars appear paused too).
    let watchesWhileStill: Bool
    var show: (LevelPace) -> Void = { _ in }

    weak var player: PlayerModel?
    var meter: LevelMeter?
    /// The song plays and the bars' owner wants them moving.
    var isWanted = false

    private var isSeen = false
    private weak var window: NSWindow?
    private var watch: NSObjectProtocol?
    private var timer: Timer?
    private var state = State.missing
    private var plan: Plan?
    private var shown: [Float]?
    private var lastPlace: TimeInterval?

    init(columnCount: Int, lag: TimeInterval, watchesWhileStill: Bool) {
        self.columnCount = columnCount
        self.lag = lag
        self.watchesWhileStill = watchesWhileStill
    }

    isolated deinit {
        timer?.invalidate()
        if let watch { NotificationCenter.default.removeObserver(watch) }
    }

    /// The window the bars are in (nil: none), watched for being seen at all.
    func attach(_ window: NSWindow?) {
        guard window !== self.window || window == nil else { return }
        if let watch { NotificationCenter.default.removeObserver(watch) }
        watch = nil
        self.window = window
        if let window {
            watch = NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.seenChanged() }
            }
        }
        seenChanged()
    }

    private func seenChanged() {
        let seen = window?.occlusionState.contains(.visible) ?? false
        guard seen != isSeen || window == nil else { return }
        isSeen = seen
        refresh()
    }

    private var isActive: Bool { isWanted && isSeen }

    private var place: TimeInterval {
        #if DEBUG
        if let stand = WashCheck.standInPlace { return stand }
        #endif
        return player?.playbackTime ?? 0
    }

    private func sample(at seconds: TimeInterval, date: Date) -> (levels: SIMD3<Float>, weight: Float)? {
        var meter = meter
        #if DEBUG
        meter = WashCheck.standInMeter ?? meter
        #endif
        guard let meter, let song = player?.currentSong, !ProcessInfo.processInfo.isLowPowerModeEnabled else { return nil }
        return meter.sample(songID: song.id, at: max(seconds, 0), date: date)
    }

    /// Looks again at everything: called when the song, playing, the speed, the bars' owner or the window changed.
    func refresh() {
        guard let now = sample(at: place, date: Date()) else {
            state = .missing
            plan = nil
            shown = nil
            lastPlace = nil
            show(.missing(isMoving: isActive))
            return setTimer(isSeen && (isActive || watchesWhileStill))
        }
        guard isActive else {
            let levels = currentLevels() ?? (0..<columnCount).map { LevelColumns.level(now.levels, column: $0, of: columnCount) }
            hold(levels)
            return setTimer(false)
        }
        lastPlace = nil
        makePlan()
        setTimer(true)
    }

    private func setTimer(_ runs: Bool) {
        guard runs != (timer != nil) else { return }
        timer?.invalidate()
        timer = nil
        guard runs else { return }
        let timer = Timer(timeInterval: Self.tick, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer.tolerance = 0.05
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func tick() {
        let here = sample(at: place, date: Date()) != nil
        switch state {
        case .missing:
            if here { refresh() }
        case .held:
            // Held by a stall: moving again once the song's place moves on.
            let place = place
            if !here || lastPlace.map({ abs(place - $0) > 0.02 }) ?? false { refresh() } else { lastPlace = place }
        case .moving:
            guard here, let plan else { return refresh() }
            let place = place
            let clock = CACurrentMediaTime()
            let stalled = lastPlace.map { abs(place - $0) < 0.02 } ?? false
            lastPlace = place
            if stalled {
                hold(currentLevels() ?? [])
            } else if abs(place - (plan.place + (clock - plan.start) * plan.speed)) > Self.slack
                || clock - plan.start > Self.reach - Self.renewal {
                makePlan()
            }
        }
    }

    private func hold(_ levels: [Float]) {
        state = .held
        plan = nil
        shown = levels
        show(.held(levels))
    }

    /// What the columns show at this moment: along the keyframes handed over, or as held.
    private func currentLevels() -> [Float]? {
        guard let plan else { return shown }
        let along = (CACurrentMediaTime() - plan.start) / Self.step
        return plan.columns.map { values in
            let index = min(max(Int(along), 0), values.count - 1)
            let next = min(index + 1, values.count - 1)
            let part = Float(min(max(along - Double(index), 0), 1))
            return values[index] * (1 - part) + values[next] * part
        }
    }

    /// The next `reach` seconds, from what the columns show now (so a seek or a new song glides, never jumps).
    private func makePlan() {
        let clock = CACurrentMediaTime()
        let date = Date()
        let place = place
        let speed = max(player?.playbackSpeed ?? 1, 0.25)
        let from = currentLevels()
        let count = Int(Self.reach / Self.step) + 1
        var columns: [[Float]] = []
        var blend: [Float] = []
        for column in 0..<columnCount {
            var value = from.flatMap { $0.indices.contains(column) ? $0[column] : nil }
            var values: [Float] = []
            values.reserveCapacity(count)
            for key in 0..<count {
                let after = Double(key) * Self.step
                let found = sample(at: place + after * speed - lag * Double(column), date: date.addingTimeInterval(after))
                let target = found.map { LevelColumns.level($0.levels, column: column, of: columnCount) } ?? 0
                if column == 0 { blend.append(found?.weight ?? 0) }
                let next = value.map { key == 0 ? $0 : LevelColumns.eased(from: $0, toward: target, after: Self.step) } ?? target
                value = next
                values.append(next)
            }
            columns.append(values)
        }
        state = .moving
        plan = Plan(start: clock, place: place, speed: speed, columns: columns)
        shown = nil
        #if DEBUG
        WashCheck.handOvers += 1
        BottomCheck.barTicks += 1
        #endif
        show(.moving(columns: columns, blend: blend, step: Self.step, start: clock))
    }
}

extension CAAnimation {
    /// The bars' frame rate: 30 a second at most (the levels' own rate), whatever the display's.
    func capAtLevelRate() {
        preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
    }
}

// MARK: The full player's bars

/// The full player's level bars (M12, D345, D348), a redesign of M11's three slabs: one row of square-cornered
/// columns across the whole bottom of the window, **side by side with no gaps**, mirrored: the bass at both edges and
/// tallest, the treble in the middle and lowest, so the middle stays quiet under the cover and the lyrics. They are
/// part of the background, not objects on it: each column is a faint wash of the cover's own colour, lightened (16 %
/// at most, under the scrim: D349), its top edge soft and its body fading down its length. **Only the song's
/// real levels** (D340): where none are here (an address without them, a plain Navidrome, offline, not fetched yet)
/// nothing is drawn, never a made-up loop; they fade in when the levels come. Not with Reduce Motion or Low Power
/// Mode. **Still whenever nothing plays** (paused, stopped, the queue's end): held where they are, no idle motion.
struct BackdropLevels: View {
    /// The window's blurred cover (the same picture as the background), nil until made.
    let picture: WashPicture?

    @Environment(PlayerModel.self) private var player
    @Environment(\.levelMeter) private var meter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        #if DEBUG
        let _ = WashCheck.barBodies += 1
        #endif
        if !reduceMotion {
            LevelGlow(
                player: player, meter: meter, songID: player.currentSong?.id, speed: player.playbackSpeed,
                isMoving: isMoving, tint: picture.map { Self.tint($0.average) }
            )
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    /// The columns' colour: the cover's own (its average), lightened toward white so it reads as light on the wash.
    static func tint(_ average: UInt32) -> CGColor {
        func channel(_ shift: UInt32) -> CGFloat { 0.55 * CGFloat(average >> shift & 0xFF) / 255 + 0.45 }
        return CGColor(srgbRed: channel(16), green: channel(8), blue: channel(0), alpha: 1)
    }

    private var isMoving: Bool {
        #if DEBUG
        if WashCheck.runsWithoutMusic { return true }
        #endif
        return player.isPlaying
    }
}

private struct LevelGlow: NSViewRepresentable {
    let player: PlayerModel
    let meter: LevelMeter?
    /// Read so a new song or speed hands the bars over again.
    let songID: String?
    let speed: Double
    let isMoving: Bool
    let tint: CGColor?

    func makeNSView(context: Context) -> LevelGlowView { LevelGlowView() }

    func updateNSView(_ view: LevelGlowView, context: Context) {
        view.setTint(tint)
        view.update(player: player, meter: meter, isMoving: isMoving)
    }
}

final class LevelGlowView: NSView {
    /// Columns in each half of the row (the row is twice this, edge to edge).
    static let perSide = 5
    /// The tallest column's share of the window's height; the corners' radius (near square).
    static let tallest: CGFloat = 0.5
    static let corner: CGFloat = 2
    /// The columns' strongest alpha (at the top, under its soft edge). Under the scrim since D349, which mutes them
    /// with the cover: 0.16 there (0.08 over the scrim before), so they stay faintly seen on dark and bright covers
    /// while the texts over a bar's top keep 7:1 and 4.5:1 (the scrim is 0.58 or more where they reach).
    static let strength: CGFloat = 0.16

    private let pacer = LevelPacer(columnCount: LevelGlowView.perSide, lag: 0.015, watchesWhileStill: true)
    private let glow = CALayer()
    /// A pair (left, right) for each column, the outermost first. Each shows one small picture of the column (its
    /// colour, soft top and fade), stretched, and a level only scales it: Core Animation composites, nothing is
    /// drawn while they move (a mask, or gradient layers resized each frame, cost the app 10 % and more of a core).
    private var bars: [[CALayer]] = []
    private var pace = LevelPace.missing(isMoving: false)
    private var laidOut = CGSize.zero
    private var tint: CGColor?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        glow.opacity = 0
        layer?.addSublayer(glow)
        for index in 0..<Self.perSide {
            let inward = CGFloat(index) / CGFloat(Self.perSide - 1)
            bars.append((0..<2).map { _ in
                let bar = CALayer()
                bar.anchorPoint = CGPoint(x: 0.5, y: 0)
                bar.contentsGravity = .resize
                bar.masksToBounds = true
                bar.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
                bar.opacity = Float(1 - 0.4 * inward)
                glow.addSublayer(bar)
                return bar
            })
        }
        paint()
        pacer.show = { [weak self] in self?.show($0) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// Never in the way of a click.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        pacer.attach(window)
    }

    func update(player: PlayerModel, meter: LevelMeter?, isMoving: Bool) {
        pacer.player = player
        pacer.meter = meter
        pacer.isWanted = isMoving
        pacer.refresh()
    }

    /// The cover's colour for the columns (white until the picture is made); a new song's eases in.
    func setTint(_ colour: CGColor?) {
        guard colour != tint else { return }
        tint = colour
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.7)
        paint()
        CATransaction.commit()
    }

    /// A soft top edge, then fading down the column's length.
    private func paint() {
        let picture = Self.column(tint ?? CGColor(gray: 1, alpha: 1))
        for bar in bars.joined() { bar.contents = picture }
    }

    /// One column's picture, 1 × 128 pixels from the top: clear, up to `strength` over its top 18 %, 40 % of that
    /// at 60 %, clear at the bottom.
    private static func column(_ colour: CGColor) -> CGImage? {
        let rows = 128
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let context = CGContext(
            data: nil, width: 1, height: rows, bitsPerComponent: 8, bytesPerRow: 4, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let gradient = CGGradient(
            colorsSpace: space,
            colors: [0, strength, strength * 0.4, 0].map { colour.copy(alpha: $0) ?? colour } as CFArray,
            locations: [0, 0.18, 0.6, 1]
        ) else { return nil }
        // The context's origin is its bottom: from the top down.
        context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: rows), end: .zero, options: [])
        return context.makeImage()
    }

    override func layout() {
        super.layout()
        guard bounds.size != laidOut else { return }
        laidOut = bounds.size
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        glow.frame = bounds
        // Edge to edge, each column exactly one share of the width: no gaps.
        let width = columnWidth
        for (index, pair) in bars.enumerated() {
            let x = width * (CGFloat(index) + 0.5)
            for (side, bar) in pair.enumerated() {
                bar.position = CGPoint(x: side == 0 ? x : bounds.width - x, y: 0)
                // Drawn once at its full height; a level only scales it (Core Animation composites, redraws nothing).
                bar.bounds.size = CGSize(width: width, height: fullHeight(column: index))
                bar.cornerRadius = Self.corner
            }
        }
        CATransaction.commit()
        show(pace)
    }

    private var columnWidth: CGFloat { bounds.width / CGFloat(Self.perSide * 2) }

    /// A column's full height: shorter toward the middle of the window.
    private func fullHeight(column: Int) -> CGFloat {
        let inward = CGFloat(column) / CGFloat(Self.perSide - 1)
        return bounds.height * Self.tallest * (1 - 0.55 * inward)
    }

    /// A column's share of its full height for its level, with a low floor.
    private func scale(_ level: Float) -> CGFloat {
        0.06 + 0.94 * CGFloat(min(max(level, 0), 1))
    }

    private func show(_ pace: LevelPace) {
        self.pace = pace
        guard bounds.width > 0, bounds.height > 0 else { return }
        switch pace {
        case .missing:
            // The keyframes already handed over run out by themselves while it fades.
            fade(to: 0)
        case .held(let levels):
            fade(to: 1)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for (index, pair) in bars.enumerated() where levels.indices.contains(index) {
                for bar in pair {
                    bar.removeAnimation(forKey: "level")
                    bar.transform = CATransform3DMakeScale(1, scale(levels[index]), 1)
                }
            }
            CATransaction.commit()
        case .moving(let columns, _, let step, let start):
            fade(to: 1)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for (index, pair) in bars.enumerated() where columns.indices.contains(index) {
                let scales = columns[index].map(scale)
                for bar in pair {
                    let motion = CAKeyframeAnimation(keyPath: "transform.scale.y")
                    motion.values = scales
                    motion.duration = step * Double(scales.count - 1)
                    motion.calculationMode = .linear
                    motion.beginTime = bar.convertTime(start, from: nil)
                    motion.fillMode = .both
                    motion.isRemovedOnCompletion = false
                    motion.capAtLevelRate()
                    bar.transform = CATransform3DMakeScale(1, scales.last ?? 1, 1)
                    bar.add(motion, forKey: "level")
                }
            }
            CATransaction.commit()
        }
    }

    private func fade(to opacity: Float) {
        guard glow.opacity != opacity else { return }
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.6)
        glow.opacity = opacity
        CATransaction.commit()
    }

    #if DEBUG
    /// The check's reading: whether the bars show, the columns with keyframes, and their levels on screen now.
    var checkReading: (isShown: Bool, moving: Int, heights: [Int]) {
        let all = Array(bars.joined())
        return (
            glow.opacity > 0,
            all.filter { $0.animation(forKey: "level") != nil }.count,
            // The levels shown, as hundredths of each column's full height (the layout can't move them).
            bars.map { Int((($0[0].presentation() ?? $0[0]).transform.m22 * 100).rounded()) }
        )
    }
    #endif
}

// MARK: The small bars

/// The small level bars beside the playing song (the iPhone's `LevelBars`, C20, D89; restyled with the full
/// player's in M12, D345): three slim capsules from the song's levels, eased as the large ones; the made-up loop
/// until the levels come (and where an address has none, D337), blending into them; still with Reduce Motion.
/// Core Animation moves them (D346). Held still while not playing, in a window nobody sees, and under the full
/// player (`levelBarsPaused`).
struct LevelBars: View {
    let color: Color
    let isPlaying: Bool

    // Optional: the bars sit in list and table cells, which can be updated once more after their list left the
    // window (M10); without the player they run the loop.
    @Environment(PlayerModel.self) private var player: PlayerModel?
    @Environment(\.levelMeter) private var meter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.levelBarsPaused) private var isPaused

    var body: some View {
        #if DEBUG
        let _ = WashCheck.barBodies += 1
        #endif
        LevelCapsules(
            player: player, meter: meter, songID: player?.currentSong?.id, speed: player?.playbackSpeed ?? 1,
            colour: NSColor(color).cgColor, isMoving: isPlaying && !isPaused, isStill: reduceMotion
        )
        .frame(width: LevelBarsView.size.width, height: LevelBarsView.size.height)
        .accessibilityHidden(true)
    }
}

private struct LevelCapsules: NSViewRepresentable {
    let player: PlayerModel?
    let meter: LevelMeter?
    let songID: String?
    let speed: Double
    let colour: CGColor
    let isMoving: Bool
    let isStill: Bool

    func makeNSView(context: Context) -> LevelBarsView { LevelBarsView() }

    func updateNSView(_ view: LevelBarsView, context: Context) {
        view.update(player: player, meter: meter, colour: colour, isMoving: isMoving, isStill: isStill)
    }
}

final class LevelBarsView: NSView {
    static let size = CGSize(width: 13, height: 16)
    private static let barWidth: CGFloat = 3
    private static let gap: CGFloat = 2
    /// The bars' heights with Reduce Motion (the iPhone's).
    private static let still: [CGFloat] = [10, 16, 7]

    private let pacer = LevelPacer(columnCount: 3, lag: 0, watchesWhileStill: false)
    private let bars: [CALayer] = (0..<3).map { _ in CALayer() }
    private var pace = LevelPace.missing(isMoving: false)
    private var isStill = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        for (index, bar) in bars.enumerated() {
            bar.anchorPoint = CGPoint(x: 0.5, y: 0)
            bar.position = CGPoint(x: Self.barWidth / 2 + CGFloat(index) * (Self.barWidth + Self.gap), y: 0)
            bar.bounds = CGRect(x: 0, y: 0, width: Self.barWidth, height: Self.still[index])
            bar.cornerRadius = Self.barWidth / 2
            layer?.addSublayer(bar)
        }
        pacer.show = { [weak self] in self?.show($0) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var intrinsicContentSize: NSSize { Self.size }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        pacer.attach(window)
    }

    func update(player: PlayerModel?, meter: LevelMeter?, colour: CGColor, isMoving: Bool, isStill: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for bar in bars where bar.backgroundColor != colour { bar.backgroundColor = colour }
        CATransaction.commit()
        self.isStill = isStill
        pacer.player = player
        pacer.meter = meter
        pacer.isWanted = isMoving && !isStill
        pacer.refresh()
    }

    /// The made-up loop (C20): bar `bar` on the clock, 0…1, up and down over 0.6, 0.8 and 1 s.
    private static func loop(bar: Int, at seconds: TimeInterval) -> Double {
        let half = loopHalf(bar)
        let phase = seconds.truncatingRemainder(dividingBy: half * 2) / half
        return phase <= 1 ? phase : 2 - phase
    }

    private static func loopHalf(_ bar: Int) -> Double { 0.3 + Double(bar) * 0.1 }

    private static func height(_ level: Double) -> CGFloat { 4 + 12 * CGFloat(min(max(level, 0), 1)) }

    private func show(_ pace: LevelPace) {
        self.pace = pace
        let wall = Date().timeIntervalSinceReferenceDate
        let clock = CACurrentMediaTime()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        for (index, bar) in bars.enumerated() {
            bar.removeAnimation(forKey: "level")
            if isStill {
                bar.bounds.size.height = Self.still[index]
                continue
            }
            switch pace {
            case .missing(let isMoving):
                bar.bounds.size.height = Self.height(Self.loop(bar: index, at: wall))
                guard isMoving else { continue }
                // The loop, in step with the clock, so a blend into real levels starts where it is.
                let half = Self.loopHalf(index)
                let motion = CABasicAnimation(keyPath: "bounds.size.height")
                motion.fromValue = Self.height(0)
                motion.toValue = Self.height(1)
                motion.duration = half
                motion.autoreverses = true
                motion.repeatCount = .infinity
                // Kept, as the keyframes are: a layer not drawn yet (a cell just made) can lose it otherwise.
                motion.isRemovedOnCompletion = false
                motion.beginTime = bar.convertTime(clock, from: nil) - wall.truncatingRemainder(dividingBy: half * 2)
                motion.capAtLevelRate()
                bar.add(motion, forKey: "level")
            case .held(let levels):
                if levels.indices.contains(index) { bar.bounds.size.height = Self.height(Double(levels[index])) }
            case .moving(let columns, let blend, let step, let start):
                guard columns.indices.contains(index) else { continue }
                let began = wall - (clock - start)
                let heights = columns[index].enumerated().map { key, level -> CGFloat in
                    let weight = Double(blend.indices.contains(key) ? blend[key] : 1)
                    let made = Self.loop(bar: index, at: began + Double(key) * step)
                    return Self.height(made * (1 - weight) + Double(level) * weight)
                }
                let motion = CAKeyframeAnimation(keyPath: "bounds.size.height")
                motion.values = heights
                motion.duration = step * Double(heights.count - 1)
                motion.calculationMode = .linear
                motion.beginTime = bar.convertTime(start, from: nil)
                motion.fillMode = .both
                motion.isRemovedOnCompletion = false
                motion.capAtLevelRate()
                bar.bounds.size.height = heights.last ?? bar.bounds.height
                bar.add(motion, forKey: "level")
            }
        }
    }

    #if DEBUG
    /// The check's reading: the bars with an animation, and whether those are the loop's.
    var checkReading: (moving: Int, looping: Int) {
        (
            bars.filter { $0.animation(forKey: "level") != nil }.count,
            bars.filter { $0.animation(forKey: "level") is CABasicAnimation }.count
        )
    }
    #endif
}
