import Foundation

/// Which engine plays what (N87; for everyone since N89, D367): Navinx's own engine for what it plays,
/// today's `CrossfadeEngine` for the rest (MP3/AAC, transcoded streams, crossfade, speeds other than 1×,
/// other formats), until a later version moves those over too.
public enum OwnEngineChoice {
    /// N87's switch ("New Playback Engine"), gone since N89: a value an earlier build stored is removed.
    static let retiredSwitchKey = "own_engine_enabled"

    /// The engine the player is made with: an `EngineRouter` over today's engine and the own one, on the
    /// iPhone and the Mac alike.
    @MainActor
    static func makeEngine(defaults: UserDefaults) -> any AudioEngine {
        defaults.removeObject(forKey: retiredSwitchKey)
        let own = SampleEngine()
        let router = EngineRouter(classic: CrossfadeEngine(), own: own) { plays($0, defaults: defaults) }
        own.onUnplayable = { [weak router] source, start in router?.unplayable(source, start: start) }
        return router
    }

    /// Whether the own engine takes `source` in this stage: a FLAC, downloaded or streamed untouched, with
    /// crossfade off. Everything else stays on today's engine.
    static func plays(_ source: SongSource, defaults: UserDefaults) -> Bool {
        guard CrossfadeSettings(defaults: defaults).seconds == 0 else { return false }
        if source.url.isFileURL { return isFLACFile(source.url) }
        // The rule N86 made for a streamed FLAC the server sends untouched (`PreciseTiming`).
        return source.timing == .progressiveFromStart
    }

    /// A file that starts with FLAC's four letters, whatever its name.
    static func isFLACFile(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: 4)) == Data([0x66, 0x4C, 0x61, 0x43])
    }
}

/// Picks the engine song by song (N87): Navinx's own for what it can play (`picks`), today's for
/// everything else. Each engine keeps its own gapless change between two songs it both plays. Where two
/// songs in a row are for different engines, the second is loaded into the other engine shortly before the
/// first ends and started when it has ended: a hand-over with a short silence, not a gapless join.
///
/// A song the own engine turns out not to play (`unplayable`), and a speed other than 1, move the current
/// song to today's engine where it stands.
@MainActor
final class EngineRouter: AudioEngine {
    var onEvent: (@MainActor (AudioEngineEvent) -> Void)?

    private let classic: any AudioEngine
    private let own: any AudioEngine
    private let picks: @MainActor (SongSource) -> Bool
    private var activeIsOwn = false
    private var active: any AudioEngine { activeIsOwn ? own : classic }
    private var idle: any AudioEngine { activeIsOwn ? classic : own }

    private var currentSource: SongSource?
    /// What the player last lined up next, however it's held here.
    private var linedUp: (source: SongSource, crossfade: Crossfade?)?
    /// The song lined up next, when it's for the other engine: handed over at the current song's end.
    private var foreignNext: SongSource?
    /// The other engine holds `foreignNext`, paused at its start.
    private var isForeignLoaded = false
    private var foreignDuration: TimeInterval?
    private var activeDuration: TimeInterval?
    private var wantsPlay = false
    private var rate: Float = 1
    private var gain: Float = 1
    /// A stop of the engine being left: what it says about it isn't the player's business.
    private var isSwitching = false
    /// "Not playing" from the active engine, held back for a turn: followed at once by its `.ended` with
    /// a hand-over to come, it was never a stop.
    private var heldStop = false
    private var heldBufferingEnd = false
    /// Songs the own engine gave back: they stay on today's engine.
    private var refused: Set<URL> = []
    /// Every song on today's engine from here on (M21, D369: the Mac's AirPlay button routes an `AVPlayer`, never
    /// the own engine's renderer, so once it's used the Mac keeps to today's engine until it's opened again).
    private var keepsToClassic = false

    /// Song-seconds before the end that the other engine loads the next song, so a stream has time to buffer.
    static let handOverLead: TimeInterval = 10

    init(classic: any AudioEngine, own: any AudioEngine, picks: @escaping @MainActor (SongSource) -> Bool) {
        self.classic = classic
        self.own = own
        self.picks = picks
        classic.onEvent = { [weak self] in self?.childEvent(fromOwn: false, $0) }
        own.onEvent = { [weak self] in self?.childEvent(fromOwn: true, $0) }
    }

    /// Which engine holds the current song (tests, and the live check).
    var isOnOwnEngine: Bool { activeIsOwn }

    var hasItem: Bool { active.hasItem }
    var currentTime: TimeInterval? { active.currentTime }

    var volume: Float {
        get { gain }
        set {
            gain = newValue
            classic.volume = newValue
            own.volume = newValue
        }
    }

    private func isForOwn(_ source: SongSource) -> Bool {
        !keepsToClassic && rate == 1 && !refused.contains(source.url) && picks(source)
    }

    /// M21 (D369): every song on today's engine from now on; the current one moves over where it stands.
    func keepToClassic() {
        guard !keepsToClassic else { return }
        keepsToClassic = true
        leaveOwnEngine()
    }

    /// Whether the active engine can take `source` as its own next song.
    private func staysOnActive(_ source: SongSource, crossfade: Crossfade?) -> Bool {
        // The own engine doesn't overlap songs in this stage.
        activeIsOwn ? isForOwn(source) && crossfade == nil : !isForOwn(source)
    }

    // MARK: Commands

    func load(_ source: SongSource, start: TimeInterval, next: SongSource?) {
        let toOwn = isForOwn(source)
        isSwitching = true
        if toOwn != activeIsOwn {
            active.stop()
            activeIsOwn = toOwn
        } else if isForeignLoaded {
            idle.stop()
        }
        isSwitching = false
        heldStop = false
        currentSource = source
        linedUp = next.map { ($0, nil) }
        foreignNext = nil
        isForeignLoaded = false
        foreignDuration = nil
        activeDuration = nil
        wantsPlay = false
        if let next, !staysOnActive(next, crossfade: nil) {
            foreignNext = next
            active.load(source, start: start, next: nil)
        } else {
            active.load(source, start: start, next: next)
        }
    }

    func setNext(_ source: SongSource?, crossfade: Crossfade?) {
        linedUp = source.map { ($0, crossfade) }
        if let source, currentSource != nil, !staysOnActive(source, crossfade: crossfade) {
            if foreignNext != source { dropForeign() }
            foreignNext = source
            active.setNext(nil, crossfade: nil)
        } else {
            dropForeign()
            active.setNext(source, crossfade: crossfade)
        }
    }

    func advanceToNext() {
        guard let next = foreignNext else {
            active.advanceToNext()
            return
        }
        // Next, with the next song on the other engine.
        isSwitching = true
        active.stop()
        isSwitching = false
        handOver(to: next)
    }

    func play(fadeIn: TimeInterval) {
        wantsPlay = true
        heldStop = false
        active.play(fadeIn: fadeIn)
    }

    func pause(fadeOut: TimeInterval) {
        wantsPlay = false
        active.pause(fadeOut: fadeOut)
    }

    func stop() {
        wantsPlay = false
        heldStop = false
        currentSource = nil
        linedUp = nil
        foreignNext = nil
        isForeignLoaded = false
        foreignDuration = nil
        activeDuration = nil
        isSwitching = true
        idle.stop()
        isSwitching = false
        active.stop()
    }

    func seek(to seconds: TimeInterval) {
        active.seek(to: seconds)
    }

    func setRate(_ rate: Float, preservesPitch: Bool) {
        self.rate = rate
        classic.setRate(rate, preservesPitch: preservesPitch)
        own.setRate(rate, preservesPitch: preservesPitch)
        // The own engine plays at normal speed only in this stage.
        if rate != 1 { leaveOwnEngine() }
    }

    /// The current song, and one lined up for the own engine, go to today's engine.
    private func leaveOwnEngine() {
        if activeIsOwn, currentSource != nil {
            moveToClassic(at: own.currentTime ?? 0)
        } else if let next = foreignNext, !activeIsOwn {
            // Lined up for the own engine: today's takes it after all.
            dropForeign()
            active.setNext(next, crossfade: linedUp?.crossfade)
        }
    }

    func resetMediaServices() {
        stop()
        classic.resetMediaServices()
        own.resetMediaServices()
    }

    // MARK: Between the engines

    /// The own engine can't play `source` after all: the current song (to be started at `start`), or
    /// (`start` nil) the one lined up next. Today's engine takes it, and every later play of it.
    func unplayable(_ source: SongSource, start: TimeInterval?) {
        if refused.count >= 500 { refused.removeAll() }
        refused.insert(source.url)
        if let start {
            guard activeIsOwn, source == currentSource else { return }
            moveToClassic(at: start)
        } else if activeIsOwn, linedUp?.source == source {
            foreignNext = source
            isForeignLoaded = false
            foreignDuration = nil
        }
    }

    /// The current song goes on in today's engine from `start`, playing or paused as it was, with the song
    /// lined up next lined up again there.
    private func moveToClassic(at start: TimeInterval) {
        guard let source = currentSource else { return }
        let wasPlaying = wantsPlay
        let next = linedUp
        isSwitching = true
        own.stop()
        classic.stop()
        isSwitching = false
        heldStop = false
        activeIsOwn = false
        foreignNext = nil
        isForeignLoaded = false
        foreignDuration = nil
        activeDuration = nil
        classic.volume = gain
        classic.load(source, start: start, next: nil)
        if let next { setNext(next.source, crossfade: next.crossfade) }
        if wasPlaying { classic.play(fadeIn: 0) }
    }

    private func dropForeign() {
        if isForeignLoaded {
            isSwitching = true
            idle.stop()
            isSwitching = false
        }
        foreignNext = nil
        isForeignLoaded = false
        foreignDuration = nil
    }

    /// The current song is over (or Next was pressed) and the next one is for the other engine: it takes
    /// over, starting from its top, and the player hears of it as of any change of song.
    private func handOver(to next: SongSource) {
        let wasLoaded = isForeignLoaded
        let duration = foreignDuration
        activeIsOwn.toggle()
        foreignNext = nil
        isForeignLoaded = false
        foreignDuration = nil
        linedUp = nil
        heldStop = false
        currentSource = next
        activeDuration = duration
        active.volume = gain
        if !wasLoaded { active.load(next, start: 0, next: nil) }
        if wantsPlay { active.play(fadeIn: 0) }
        onEvent?(.advanced)
        // The waiting song's length was held back while it waited.
        if let duration { onEvent?(.duration(duration)) }
    }

    private func childEvent(fromOwn: Bool, _ event: AudioEngineEvent) {
        guard !isSwitching else { return }
        guard fromOwn == activeIsOwn else {
            // The song waiting in the other engine: nobody hears about it until it's the current one.
            switch event {
            case .duration(let seconds): foreignDuration = seconds
            case .failed, .ended: isForeignLoaded = false
            default: break
            }
            return
        }
        switch event {
        case .position(let seconds):
            onEvent?(event)
            loadForeignIfDue(at: seconds)
        case .duration(let seconds):
            activeDuration = seconds
            onEvent?(event)
        case .advanced:
            currentSource = linedUp?.source ?? currentSource
            linedUp = nil
            activeDuration = nil
            onEvent?(event)
        case .playing(false) where wantsPlay && foreignNext != nil:
            // Perhaps the song's end, with a hand-over to come: told a turn later unless `.ended` follows.
            heldStop = true
            heldBufferingEnd = false
            Task { [weak self] in
                guard let self, heldStop else { return }
                heldStop = false
                wantsPlay = false
                onEvent?(.playing(false))
                if heldBufferingEnd { onEvent?(.buffering(false)) }
            }
        case .buffering(false) where heldStop:
            heldBufferingEnd = true
        case .ended:
            if let next = foreignNext {
                handOver(to: next)
            } else {
                currentSource = nil
                onEvent?(event)
            }
        case .failed:
            wantsPlay = false
            onEvent?(event)
        default:
            onEvent?(event)
        }
    }

    private func loadForeignIfDue(at seconds: TimeInterval) {
        guard let next = foreignNext, !isForeignLoaded, let duration = activeDuration, duration > 0,
              seconds >= duration - Self.handOverLead else { return }
        isForeignLoaded = true
        foreignDuration = nil
        idle.volume = gain
        idle.load(next, start: 0, next: nil)
    }
}
