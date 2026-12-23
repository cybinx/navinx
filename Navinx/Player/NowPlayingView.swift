import AppCore
import Lyrics
import PlaybackKit
import SubsonicKit
import SwiftUI
import UIKit

/// Flutter `NowPlayingScreen` in its glass look, always dark: three pages side by side (the player,
/// the lyrics and the queue) under one top bar. Star ratings show under the title when Settings
/// turns them on (C22).
struct NowPlayingView: View {
    @Environment(PlayerModel.self) private var player
    @Environment(AccountModel.self) private var account
    @Environment(DownloadModel.self) private var downloads
    @Environment(ToastCenter.self) private var toasts
    @Environment(\.dismiss) private var dismiss
    /// The open and close (C26); nil in previews.
    @Environment(PlayerOpening.self) private var transition: PlayerOpening?
    @Environment(\.nowPlayingHidesCover) private var hidesCover
    /// While the host draws the page moved, its own safe area moves with it (C74).
    @Environment(\.nowPlayingIsMoved) private var isMoved
    @Environment(\.scenePhase) private var scenePhase
    /// Set on the Duo's inner display, where the page is a half beside the app (C30 bug 17).
    @Environment(\.nowPlayingArea) private var area
    /// The inner display's full screen and its panel (C84); nil in the full-screen presentation and previews.
    @Environment(DuoFullScreen.self) private var fullScreen: DuoFullScreen?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(LyricsSettings.holdsScreenAwake) private var keepsScreenOn = true
    @AppStorage(LyricsSettings.showsCurrentLineCapsule) private var showsLyricPill = false
    @AppStorage(PlayerDisplayOptions.showsRatingStars) private var showsStarRatings = false
    /// The lyrics lookup's answer (D179): nil until the user is asked, or flips the Settings switch.
    @AppStorage(LyricsSettings.lrclibFallback) private var lyricsLookupAnswer: Bool?
    /// The question is shown at most once for this view, however its conditions come and go.
    @State private var hasAskedLyricsLookup = false
    @State private var showsLyricsLookupQuestion = false
    /// Bumped to load the current song's lyrics again, after a yes to the question.
    @State private var lyricsReloads = 0
    /// What `lyrics` were loaded for, so the question waits for the current song's own answer.
    @State private var lyricsLoadedFor: LoadKey?

    /// What `loadCover` has decoded. What's already in memory is drawn without waiting for it
    /// (`NowPlayingCovers`), so the first frame has the cover and the backdrop.
    @State private var cover: UIImage?
    @State private var tinyCover: UIImage?
    @State private var coverFailed = false
    @State private var songSheets = SongSheets()
    /// The page's safe-area insets at rest, held while it is moved (C74).
    @State private var restInsets: EdgeInsets?
    /// The page showing: 0 the player, 1 the lyrics, 2 the queue.
    @State private var scrolledPage: Int? = 0
    /// The current song's lyrics; nil while loading.
    @State private var lyrics: [LyricLine]?
    /// The song `lyrics` are for.
    @State private var lyricsSongID: String?
    /// The lyrics' translation (C38), one for the app.
    @State private var translation = LyricsTranslationModel.shared
    /// The full-screen panel's last page, which it keeps while it slides out (C89).
    @State private var lastAside: DuoFullScreen.Aside?
    /// The panel's pages built now: the one showing, and while a switch or a close slides, the one leaving
    /// (C89). One coming in is built a frame before its slide, off where it starts; one gone is dropped once the
    /// slide has ended, so VoiceOver never reaches a page off the display.
    @State private var asidePages: Set<DuoFullScreen.Aside> = []

    /// What the cover or the lyrics are loaded for.
    private struct LoadKey: Hashable {
        var id: String?
        var isOnline: Bool
        /// The lyrics' reloads (`lyricsReloads`), or the cover's arrivals after a stand-in (N110).
        var reload = 0
    }

    private var page: Int { scrolledPage ?? 0 }

    /// Over the whole inner display (C84).
    private var isFullScreen: Bool { area != nil && fullScreen?.isOn == true }

    /// The panel beside the player in full screen (C84).
    private var aside: DuoFullScreen.Aside? { isFullScreen ? fullScreen?.aside : nil }

    /// The lyrics are showing: their page, or their panel in full screen.
    private var showsLyrics: Bool { page == 1 || aside == .lyrics }

    private var lyricsKey: LoadKey {
        LoadKey(id: player.currentSong?.id, isOnline: account.client != nil, reload: lyricsReloads)
    }

    /// D179: on the lyrics page, the current song's lyrics loaded online and empty, never answered.
    private var wantsLyricsLookupQuestion: Bool {
        let key = lyricsKey
        return LyricsLookupPermission.asks(
            answer: lyricsLookupAnswer,
            isLyricsPageShowing: showsLyrics,
            lines: lyrics,
            linesAreForCurrentSong: key.id != nil && lyricsLoadedFor == key,
            isOnline: key.isOnline
        )
    }

    /// The cover and the backdrop to draw now: the cached ones for the current song, else the last
    /// ones, which stay up until the new song's are ready.
    private var cachedCovers: (cover: UIImage?, tiny: UIImage?) {
        NowPlayingCovers.cached(for: player.currentSong?.coverArt, client: account.client)
    }

    var body: some View {
        let backdrop = cachedCovers.tiny ?? tinyCover
        // Moved, the page keeps the layout it had at rest, its backdrop too (C74).
        let pinned = NowPlayingRestInsets.pinned(rest: restInsets, isMoved: isMoved)
        GeometryReader { proxy in
            let insets = NowPlayingRestInsets.layout(live: proxy.safeAreaInsets, pinned: pinned)
            let metrics = NowPlayingMetrics(
                width: proxy.size.width + insets.leading + insets.trailing,
                height: proxy.size.height + insets.top + insets.bottom,
                top: insets.top,
                bottom: insets.bottom
            )
            let isLandscape = metrics.width > metrics.height
            pages(proxy, metrics: metrics, insets: insets, pinned: pinned, isLandscape: isLandscape)
        }
        .onGeometryChange(for: EdgeInsets.self) { $0.safeAreaInsets } action: { insets in
            if !isMoved { restInsets = insets }
        }
        .background {
            // C104 part 2 (the owner on a real Duo: a tap on Library or Search beside the player doesn't switch to
            // it; a slide across the tabs does). The wash is drawn half as big again as the page, turning and
            // drifting; beside the app the host cuts off what of it lies over the app's half, but a touch there was
            // still a touch on now playing (logged: taps at Library, Search, History and the gear hit the root's
            // host, not their buttons; Home and New, further left, were reached). The right part of the app's half
            // was dead to a touch that began there, and where it began to be so moved with the wash. Beside the app
            // the wash takes no touches, and the page's own frame is what a pull or a swipe starts on.
            CoverWash(image: backdrop, brightness: NowPlayingCovers.brightness(of: backdrop), pinnedInsets: pinned)
                .allowsHitTesting(area == nil)
        }
        .modifier(OwnFrameTakesTouches(isOn: area != nil))
        .overlay(alignment: .bottom) {
            // The root view's toasts stay behind this screen. Beside the app on the Duo it's in the root
            // view's own window, under its toasts, so they aren't drawn twice (C32).
            if area == nil, let toast = toasts.current {
                ToastView(toast: toast)
                    .padding(.bottom, 24)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.snappy, value: toasts.current)
        // A pull down in the lyrics or the queue scrolls them; only the player's page closes (Flutter).
        .onChange(of: page, initial: true) { transition?.isOnPlayerPage = page == 0 }
        .songSheets(songSheets)
        // Both again when the server comes back (C32): offline, a cover not downloaded has no address and
        // lyrics not saved can't be asked for.
        .task(id: LoadKey(
            id: player.currentSong?.coverArt,
            isOnline: account.client != nil,
            reload: CoverArrivals.shared.count(player.currentSong?.coverArt)
        )) { await loadCover() }
        .task(id: lyricsKey) { [lyricsKey] in await loadLyrics(for: lyricsKey) }
        // Asked once, the first time the lyrics page has nothing to show (D179). Either answer is saved.
        .onChange(of: wantsLyricsLookupQuestion, initial: true) { _, wants in
            guard wants, !hasAskedLyricsLookup else { return }
            hasAskedLyricsLookup = true
            showsLyricsLookupQuestion = true
        }
        .alert(LyricsLookupPermission.title, isPresented: $showsLyricsLookupQuestion) {
            Button(LyricsLookupPermission.allowTitle) {
                lyricsLookupAnswer = true
                // The same loading again, so this song's lyrics appear without leaving the page.
                lyricsReloads += 1
            }
            Button(LyricsLookupPermission.declineTitle, role: .cancel) { lyricsLookupAnswer = false }
        } message: {
            Text(LyricsLookupPermission.message)
        }
        // Each new lyric is checked for a translation, and translated if the button was left on (C38).
        .onChange(of: lyrics, initial: true) { translation.show(songID: lyricsSongID, lines: lyrics) }
        .onAppear {
            translation.onFailure = { [toasts] in toasts.show("Translation isn't available for these lyrics") }
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-UITestLyricsPage") { scrolledPage = 1 }
            if ProcessInfo.processInfo.arguments.contains("-UITestQueuePage") { scrolledPage = 2 }
            #endif
        }
        #if DEBUG
        // `-UITestFullScreenCycle` (C84, for films): beside the app, full screen, the queue, the lyrics in its place,
        // the panel closed, the half again, every 2 s; then full screen and the chevron's close from there.
        .task {
            guard ProcessInfo.processInfo.arguments.contains("-UITestFullScreenCycle"), area != nil else { return }
            let steps: [() -> Void] = [toggleFullScreen, { go(toPage: 2) }, { go(toPage: 1) }, { go(toPage: 1) }, toggleFullScreen]
            for step in steps + [toggleFullScreen, close] {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                step()
            }
        }
        #endif
        // Nothing left to show.
        .onChange(of: player.currentSong == nil) { _, isEmpty in
            if isEmpty { close() }
        }
        .onChange(of: showsLyrics) { syncKeepingScreenOn() }
        .onChange(of: aside) { _, aside in if let aside { lastAside = aside } }
        .onChange(of: scenePhase) { syncKeepingScreenOn() }
        .onChange(of: keepsScreenOn) { syncKeepingScreenOn() }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        // Always dark. Beside the app on the Duo it's dark on its own: a preference would turn the app too.
        .environment(\.colorScheme, .dark)
        .preferredColorScheme(area == nil ? .dark : nil)
    }

    /// Back into the mini-player, with the animation (C26).
    private func close() {
        guard let transition else { return dismiss() }
        // From full screen, back to the half first (C84).
        if isFullScreen, let fullScreen {
            fullScreen.close(reduceMotion: reduceMotion) { transition.close() }
        } else {
            transition.close()
        }
    }

    /// Flutter `_syncLyricsWakelock`: the screen stays on while the lyrics are showing.
    private func syncKeepingScreenOn() {
        UIApplication.shared.isIdleTimerDisabled = showsLyrics && keepsScreenOn && scenePhase == .active
    }

    /// Flutter's 300 ms slide between pages; in full screen the lyrics and the queue open in the panel (C84).
    private func go(toPage newPage: Int) {
        if isFullScreen, let fullScreen {
            switch newPage {
            case 1: switchAside(to: .lyrics, in: fullScreen)
            case 2: switchAside(to: .queue, in: fullScreen)
            default: break
            }
            return
        }
        withAnimation(.easeInOut(duration: 0.3)) { scrolledPage = newPage }
    }

    /// The bar: over the whole inner display, or back to the half (C84). Full screen starts on the player alone.
    private func toggleFullScreen() {
        guard let fullScreen else { return }
        let isOn = !fullScreen.isOn
        changeFullScreen {
            fullScreen.set(isOn)
            if isOn { scrolledPage = 0 }
        }
    }

    /// A change of the full screen or its panel: everything that moves in the app's spring; with Reduce Motion a
    /// cross-fade of the window, the change made under it at once.
    private func changeFullScreen(_ change: () -> Void) {
        fullScreen?.change(reduceMotion: reduceMotion, change, completion: trimAsidePages)
    }

    /// Opens, swaps or closes the panel (C89): a page not built yet is built first, off where its slide starts,
    /// and the slide runs a frame later.
    private func switchAside(to target: DuoFullScreen.Aside, in fullScreen: DuoFullScreen) {
        if asidePages.contains(target) {
            changeFullScreen { fullScreen.toggle(target) }
            return
        }
        withTransaction(\.disablesAnimations, true) { _ = asidePages.insert(target) }
        Task { @MainActor in
            await DuoSplitChrome.frames(1)
            changeFullScreen { fullScreen.toggle(target) }
        }
    }

    /// Once a slide has ended, only the page showing stays built.
    private func trimAsidePages() {
        let keep: Set<DuoFullScreen.Aside> = aside.map { [$0] } ?? []
        if asidePages != keep { withTransaction(\.disablesAnimations, true) { asidePages = keep } }
    }

    /// The three pages side by side, which swipe: the player, the lyrics and the queue.
    private func pages(
        _ proxy: GeometryProxy,
        metrics: NowPlayingMetrics,
        insets: EdgeInsets,
        pinned: EdgeInsets?,
        isLandscape: Bool
    ) -> some View {
        let duo = duoShape(proxy, metrics: metrics, insets: insets)
        return ScrollView(.horizontal) {
            HStack(spacing: 0) {
                Group {
                    if let duo {
                        // The Duo's own layout reaches over the strip, where its rail stands (C84).
                        duoPage(duo, metrics: metrics)
                            .frame(width: proxy.size.width + insets.leading + insets.trailing, height: proxy.size.height)
                    } else if isLandscape {
                        landscape(metrics, insets: insets).pageFrame(proxy, insets: insets)
                    } else {
                        portrait(metrics).pageFrame(proxy, insets: insets)
                    }
                }
                .id(0)
                // In full screen the lyrics and the queue are the panel's (C84): these pages stay, off the display
                // and still, so the scroll view and the player's page keep who they are and move in one animation.
                LyricsPage(
                    lines: lyrics,
                    songID: player.currentSong?.id,
                    metrics: metrics,
                    isLandscape: isLandscape,
                    isActive: page == 1 && !isFullScreen
                )
                .pageFrame(proxy, insets: insets)
                .accessibilityHidden(isFullScreen)
                .id(1)
                QueuePage(metrics: metrics, isLandscape: isLandscape, isActive: page == 2 && !isFullScreen)
                    .pageFrame(proxy, insets: insets)
                    .accessibilityHidden(isFullScreen)
                    .id(2)
            }
            .scrollTargetLayout()
        }
        .scrollDisabled(isFullScreen)
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $scrolledPage)
        .scrollIndicators(.hidden)
        // Paging goes by the scroll view's own width, so it spans the screen and each page keeps
        // clear of landscape's margins itself.
        .nowPlayingCovers(.container, edges: .horizontal, pinned: pinned)
        // The queue runs up behind the top bar.
        .scrollClipDisabled()
        .overlay(alignment: .top) { topBar(metrics, insets: insets, isLandscape: isLandscape, isDuo: duo != nil) }
        // The full-screen bar on the hinge's side, on the inner display only (C84).
        .overlay(alignment: .leading) {
            if area != nil, fullScreen != nil {
                DuoFullScreenBar(isOn: isFullScreen, toggle: toggleFullScreen, opening: transition)
                    .keepsSplitSwipe(.fullScreenBar, transition)
            }
        }
    }

    // MARK: The iPhone Duo (C84)

    /// The Duo's arrangement of the player's page, or nil on a phone: the cover display (a strip on one side)
    /// or the inner display (beside the app, or over all of it).
    private func duoShape(_ proxy: GeometryProxy, metrics: NowPlayingMetrics, insets: EdgeInsets) -> DuoPlayerShape? {
        let size = CGSize(width: proxy.size.width + insets.leading + insets.trailing, height: proxy.size.height)
        if let area {
            let arrangement: DuoPlayerArrangement = isFullScreen ? (aside == nil ? .wide : .columnBesideAside) : .column
            return DuoPlayerShape(
                size: size,
                arrangement: arrangement,
                railSide: .trailing,
                railWidth: max(insets.trailing, DuoPlayerPlan.ownRailWidth),
                barWidth: DuoPlayerPlan.barWidth,
                bottomInset: insets.bottom,
                // The half's and the whole display's layouts, whatever the width while it widens (`DuoPlayerReach`).
                displayWidth: area.maxX
            )
        }
        guard let strip = DuoPlayerPlan.strip(leading: insets.leading, trailing: insets.trailing) else { return nil }
        return DuoPlayerShape(
            size: size,
            arrangement: size.width > size.height ? .wide : .column,
            railSide: strip.side,
            railWidth: strip.width,
            bottomInset: insets.bottom
        )
    }

    /// The player's page on the Duo: the cover, the rows and the rail in the strip, and in full screen the panel.
    private func duoPage(_ shape: DuoPlayerShape, metrics: NowPlayingMetrics) -> some View {
        DuoPlayerLayout(shape: shape) {
            // On the inner display the panel is always there, off the page's trailing edge while closed, so its
            // open and close are one slide that a change mid-way turns round (C89: an inserted view's transition
            // played back badly).
            if area != nil, fullScreen != nil {
                sideAside(shape: shape, metrics: metrics)
                    .duoPlayerPiece(.aside)
            }
            artwork.keepsSplitSwipe(.cover, transition).duoPlayerPiece(.art)
            lyricPill(isSmall: true, isLandscape: false).duoPlayerPiece(.pill)
            titleRow(titleSize: metrics.isSmall ? 20 : 24, artistSize: metrics.isSmall ? 15 : 18, spacing: metrics.isSmall ? 2 : 4)
                .duoPlayerPiece(.title)
            starRow(isCompact: true).duoPlayerPiece(.stars)
            PlaybackProgress().keepsSplitSwipe(.progress, transition).duoPlayerPiece(.progress)
            controls(withModes: false).duoPlayerPiece(.transport)
            VolumeBar().keepsSplitSwipe(.volume, transition).duoPlayerPiece(.volume)
            sideRail.duoPlayerPiece(.rail)
        }
    }

    /// The queue or the lyrics right of the hinge in full screen. Switching slides them as one strip (C89): from
    /// the lyrics to the queue the lyrics leave to the right as the queue comes in from the hinge's side, and back
    /// the same way reversed; a switch mid-way turns round (both are built until the slide ends).
    @ViewBuilder
    private func sideAside(shape: DuoPlayerShape, metrics: NowPlayingMetrics) -> some View {
        let frame = DuoPlayerPlan.aside(shape.arranged(.columnBesideAside))
        let asideMetrics = NowPlayingMetrics(width: frame.width, height: frame.height, top: 0, bottom: metrics.bottom)
        let shown = aside ?? lastAside
        if !asidePages.isEmpty {
            let shift = DuoAsideSlide.offsets(showsQueue: shown == .queue, width: frame.width)
            ZStack {
                if asidePages.contains(.lyrics) {
                    LyricsPage(lines: lyrics, songID: player.currentSong?.id, metrics: asideMetrics, isLandscape: false, isActive: aside == .lyrics)
                        .offset(x: shift.lyrics)
                        .transition(.identity)
                }
                if asidePages.contains(.queue) {
                    QueuePage(metrics: asideMetrics, isLandscape: false, isActive: aside == .queue)
                        .offset(x: shift.queue)
                        .transition(.identity)
                }
            }
            .clipped()
            // It comes in by the layout's slide, never by a fade.
            .transition(.identity)
            .allowsHitTesting(aside != nil)
            // One container element (the identifier alone landed on every row inside).
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("nowPlayingAside")
            .accessibilityHidden(aside == nil)
        } else {
            Color.clear.accessibilityHidden(true)
        }
    }

    /// The column in the strip: the playback modes and the pages, then AirPlay and ⋯ (C91).
    private var sideRail: some View {
        let idle = Color.white.opacity(0.7)
        return VStack(spacing: 12) {
            toggle("Shuffle", systemImage: "shuffle", isOn: player.isShuffled, size: 44) { player.toggleShuffle() }
            toggle(
                "Repeat",
                systemImage: player.repeatMode == .one ? "repeat.1" : "repeat",
                isOn: player.repeatMode != .off,
                size: 44
            ) {
                player.toggleRepeat()
            }
            GlassCircleButton(label: "Lyrics", systemImage: "quote.bubble", size: 44, iconSize: 19, color: idle, persistent: showsLyrics) {
                go(toPage: isFullScreen ? 1 : (page == 1 ? 0 : 1))
            }
            .accessibilityValue(isFullScreen ? (aside == .lyrics ? "Open" : "Closed") : "")
            .accessibilityIdentifier("nowPlayingLyrics")
            GlassCircleButton(label: "Queue", systemImage: "list.bullet", size: 44, iconSize: 19, color: idle, persistent: page == 2 || aside == .queue) {
                go(toPage: isFullScreen ? 2 : (page == 2 ? 0 : 2))
            }
            .accessibilityValue(isFullScreen ? (aside == .queue ? "Open" : "Closed") : "")
            .accessibilityIdentifier("nowPlayingQueue")
            RoutePickerButton()
                .frame(width: 44, height: 44)
                .accessibilityIdentifier("airPlay")
            moreButton(size: 44)
        }
        .fixedSize()
    }

    // MARK: Layouts

    private func portrait(_ metrics: NowPlayingMetrics) -> some View {
        VStack(spacing: 0) {
            artwork
                .padding(.horizontal, metrics.artHorizontal)
                .padding(.vertical, metrics.artVertical)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.top, metrics.topBarGap)
            lyricPill(isSmall: metrics.isSmall, isLandscape: false)
            titleRow(
                titleSize: metrics.isSmall ? 20 : 24,
                artistSize: metrics.isSmall ? 15 : 18,
                spacing: metrics.isSmall ? 2 : 4
            )
            .padding(.horizontal, 32)
            .padding(.vertical, metrics.titleVertical)
            starRow(isCompact: metrics.isSmall)
                .padding(.horizontal, 32)
                .padding(.vertical, metrics.isSmall ? 0 : 2)
            PlaybackProgress()
                .padding(.horizontal, 32)
                .padding(.bottom, metrics.sliderBottom)
            controls(withModes: true)
                .padding(.horizontal, 32)
                .padding(.bottom, metrics.controlsBottom)
            VolumeBar()
                .padding(.horizontal, 32)
            bottomActions
                .padding(.bottom, metrics.bottomActions)
        }
    }

    /// Flutter's split: 5 parts artwork, 16 pt, 6 parts controls.
    private func landscape(_ metrics: NowPlayingMetrics, insets: EdgeInsets) -> some View {
        GeometryReader { proxy in
            let leading: CGFloat = insets.leading > 0 ? 16 : 20
            let trailing: CGFloat = insets.trailing > 0 ? 16 : 20
            let part = (proxy.size.width - leading - trailing - 16) / 11

            HStack(spacing: 16) {
                VStack(spacing: 0) {
                    artwork
                        .padding(.horizontal, 12)
                        .padding(.vertical, 4)
                        .frame(maxHeight: .infinity)
                    lyricPill(isSmall: true, isLandscape: true)
                }
                .frame(width: part * 5)
                .frame(maxHeight: .infinity)
                VStack(spacing: 0) {
                    titleRow(titleSize: 19, artistSize: 14, spacing: 2)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 2)
                    starRow(isCompact: true)
                        .padding(.horizontal, 16)
                    PlaybackProgress()
                        .padding(.horizontal, 16)
                        .padding(.top, 4)
                        .padding(.bottom, 4)
                    controls(withModes: true)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 2)
                    VolumeBar()
                        .padding(.horizontal, 16)
                        .padding(.bottom, 2)
                    bottomActions
                }
                .frame(maxWidth: 500)
                .frame(width: part * 6)
            }
            .padding(.leading, leading)
            .padding(.trailing, trailing)
            .padding(.top, insets.top > 0 ? 44 : 48)
            .padding(.bottom, 4)
        }
    }

    // MARK: Pieces

    @ViewBuilder
    private func lyricPill(isSmall: Bool, isLandscape: Bool) -> some View {
        if showsLyricPill, let lyrics, !lyrics.isEmpty {
            CurrentLineCapsule(lines: lyrics, isSmall: isSmall, isLandscape: isLandscape) { go(toPage: 1) }
        }
    }

    /// Flutter `_buildStarRatingRow`: only with Settings' switch on and a song (C22).
    @ViewBuilder
    private func starRow(isCompact: Bool) -> some View {
        if showsStarRatings, player.currentSong != nil {
            RatingStars(isCompact: isCompact)
        }
    }

    /// The grabber and the top bar. On the Duo's player page only the grabber (C91, D273: the chevron and ⋯ went,
    /// ⋯ to the rail); a tap on it closes, as the swipe down does. Phones keep 1.1's: the chevron and ⋯ at the
    /// top, no grabber in landscape (D275). ✕ on the lyrics and queue pages, and Translate, stay.
    private func topBar(_ metrics: NowPlayingMetrics, insets: EdgeInsets, isLandscape: Bool, isDuo: Bool) -> some View {
        let showsTopButtons = !isDuo && page == 0
        let hasTopInset = metrics.top > 0
        // Clear of the display's rounded corners where no safe area keeps it so (the Duo, C30 bug 18).
        let sides = NowPlayingCorners.topBarSides(
            top: insets.top,
            leading: insets.leading,
            trailing: insets.trailing,
            isLandscape: isLandscape,
            // In full screen the page's leading side is the display's edge, not the hinge (C84).
            leadingIsHinge: (area?.minX ?? 0) > 0
        )
        // Low only on a short page: the inner display's full screen keeps the half's top bar where it was (C84).
        let isLow = isLandscape && metrics.height < 520
        return ZStack(alignment: .top) {
            if isDuo && page == 0 {
                closeGrabber(hasTopInset: hasTopInset)
            } else if !isLandscape {
                Capsule()
                    .fill(.white.opacity(0.4))
                    .frame(width: 36, height: 5)
                    .padding(.top, hasTopInset ? 8 : 16)
            }
            HStack {
                // On a phone's player page the chevron closes; on the lyrics and queue pages ✕ goes back to the
                // player.
                if showsTopButtons {
                    GlassCircleButton(label: "Close", systemImage: "chevron.down", size: 38, iconSize: 15.5) { close() }
                        .accessibilityIdentifier("nowPlayingClose")
                } else if page != 0 {
                    GlassCircleButton(label: "Back", systemImage: "xmark", size: 38, iconSize: 15.5) { go(toPage: 0) }
                        .accessibilityIdentifier("nowPlayingClose")
                }
                Spacer()
                // On the lyrics page, when they can be translated here (C38).
                if showsLyrics, translation.showsButton {
                    GlassCircleButton(
                        label: "Translate",
                        systemImage: "translate",
                        size: 38,
                        iconSize: 16,
                        color: translation.isLit ? Palette.accent : .white
                    ) { translation.toggle() }
                    .accessibilityValue(translation.isLit ? "On" : "Off")
                    .accessibilityIdentifier("lyricsTranslate")
                    .transition(.opacity.combined(with: .scale(scale: 0.8)))
                }
                // ⋯ at the top on every page of a phone's player, as in 1.1 (D275).
                if !isDuo {
                    GlassMenuButton(label: "More", systemImage: "ellipsis", size: 38, iconSize: 16.5) {
                        NowPlayingMoreItems()
                    }
                    .accessibilityIdentifier("nowPlayingMore")
                }
            }
            .frame(minHeight: 38)
            .padding(.leading, sides.leading)
            .padding(.trailing, sides.trailing)
            .padding(.top, isLow ? (hasTopInset ? 4 : 8) : (hasTopInset ? 14 : 22))
            .animation(.easeOut(duration: 0.25), value: showsLyrics && translation.showsButton)
        }
    }

    /// The grabber on the player's page, also a button: a tap closes (C91), so VoiceOver and a turned page, which
    /// never dragged, keep a way out with the chevron gone. Its touch area is bigger than the capsule.
    private func closeGrabber(hasTopInset: Bool) -> some View {
        Button(action: close) {
            Capsule()
                .fill(.white.opacity(0.4))
                .frame(width: 36, height: 5)
                .padding(.top, hasTopInset ? 8 : 16)
                .padding(.bottom, 10)
                .frame(width: 88)
                // (C104 part 2: its touch area reaches 17 pt further down than it is drawn, 48 pt in all: a tap at
                // the display's very top edge isn't always the app's.)
                .contentShape(Rectangle().size(width: 88, height: 48))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Close")
        .accessibilityIdentifier("nowPlayingClose")
    }

    /// ⋯ with the song's menu in the Duo's rail since its top bar lost it (C91, D273), in the rail's look: no glass
    /// until pressed, the idle white. Phones keep it at the top (D275).
    private func moreButton(size: CGFloat) -> some View {
        GlassMenuButton(label: "More", systemImage: "ellipsis", size: size, iconSize: 19, color: .white.opacity(0.7), persistent: false) {
            NowPlayingMoreItems()
        }
        .accessibilityIdentifier("nowPlayingMore")
    }

    /// Flutter `_buildArtwork`: smaller while paused, springing back on playing, with a sideways
    /// swipe for the next and previous song.
    private var artwork: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay { coverImage }
            .clipShape(.rect(cornerRadius: 16))
            // Where the flying cover lands (C26), before the paused scale, which the flight adds.
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { transition?.coverMoved(to: $0) }
            // And in the page's own space, where it lands beside the app whatever the page's slide (C89).
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(NowPlayingMorph.pageSpace)) } action: {
                transition?.coverMoved(inPage: $0)
            }
            .shadow(color: .black.opacity(0.35), radius: 12, y: 10)
            .scaleEffect(player.isPlaying ? 1 : 0.86)
            .opacity(hidesCover ? 0 : 1)
            .animation(.timingCurve(0.34, 1.25, 0.64, 1, duration: 0.48), value: player.isPlaying)
            .contentShape(.rect)
            .accessibilityElement()
            .accessibilityLabel("Cover")
            .accessibilityIdentifier("nowPlayingCover")
            // Not from by the Duo's full-screen bar: a swipe meant for it never changes the song (C91, D273).
            .gesture(SidewaysFling(declines: { [area, transition] start in
                area != nil && DuoBarZone.covers(start, bar: transition?.swipeGuards[.fullScreenBar])
            }) { speed in
                if speed < -250 {
                    player.skipNext()
                } else if speed > 250 {
                    player.skipPrevious()
                }
            })
    }

    @ViewBuilder
    private var coverImage: some View {
        if let cover = cachedCovers.cover ?? cover {
            Image(uiImage: cover).resizable().scaledToFill()
        } else if player.currentSong?.coverArt == nil {
            // The plain clef (D187) on the failed cover's ground, in its grey.
            Color(hex: 0x303030).overlay {
                Image("Logo")
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .frame(height: 64)
                    .foregroundStyle(.white.opacity(0.54))
            }
        } else if coverFailed {
            Color(hex: 0x303030).overlay {
                Image(systemName: "music.note")
                    .font(.system(size: 64))
                    .foregroundStyle(.white.opacity(0.54))
            }
        }
    }

    private func titleRow(titleSize: CGFloat, artistSize: CGFloat, spacing: CGFloat) -> some View {
        let song = player.currentSong
        let isStarred = song?.starred ?? false
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: spacing) {
                ScrollingLabel(text: song?.title ?? "", font: .system(size: titleSize, weight: .bold))
                    .foregroundStyle(.white)
                    .accessibilityIdentifier("nowPlayingTitle")
                    // (Beside the app a long title's own frame reaches over the app's half: no touches there, C104.)
                    .allowsHitTesting(area == nil)
                // A tap asks where to go: the artist (or each of several) or the album (C84, the owner's).
                NowPlayingArtistMenu(song: song, font: .system(size: artistSize), color: .white.opacity(0.75))
                    .accessibilityIdentifier("nowPlayingArtist")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            GlassCircleButton(
                label: isStarred ? "Remove from favorites" : "Add to favorites",
                systemImage: isStarred ? "heart.fill" : "heart",
                size: 36,
                iconSize: 14.5,
                color: isStarred ? Palette.accent : .white
            ) {
                Task { await player.toggleFavorite() }
            }
            GlassMenuButton(label: "Add to", systemImage: "plus", size: 36, iconSize: 15) {
                if let song { AddToItems(song: song) }
            }
            .accessibilityIdentifier("nowPlayingAddTo")
        }
    }

    /// Flutter `PlaybackControls` (glass): evenly spaced, with Next never disabled (D25). Here and
    /// throughout this screen, symbols are sized to match Flutter's glyphs as drawn: at the same
    /// point size, SF Symbols come out larger than Cupertino icons.
    /// `withModes`: shuffle and repeat at the ends; on the Duo they stand in the rail (C84).
    private func controls(withModes: Bool) -> some View {
        let repeatOn = player.repeatMode != .off
        return HStack(spacing: 0) {
            Spacer(minLength: 0)
            if withModes {
                toggle("Shuffle", systemImage: "shuffle", isOn: player.isShuffled) { player.toggleShuffle() }
                Spacer(minLength: 0)
            }
            GlassCircleButton(label: "Previous", systemImage: "backward.fill", size: 62, iconSize: 25, persistent: false) {
                player.skipPrevious()
            }
            .accessibilityIdentifier("nowPlayingPrevious")
            Spacer(minLength: 0)
            GlassCircleButton(
                label: player.isPlaying ? "Pause" : "Play",
                systemImage: player.isPlaying ? "pause.fill" : "play.fill",
                size: 76,
                iconSize: 37,
                persistent: false
            ) {
                player.playOrPause()
            }
            .accessibilityIdentifier("nowPlayingPlayPause")
            Spacer(minLength: 0)
            GlassCircleButton(label: "Next", systemImage: "forward.fill", size: 62, iconSize: 25, persistent: false) {
                player.skipNext()
            }
            .accessibilityIdentifier("nowPlayingNext")
            Spacer(minLength: 0)
            if withModes {
                toggle(
                    "Repeat",
                    systemImage: player.repeatMode == .one ? "repeat.1" : "repeat",
                    isOn: repeatOn
                ) {
                    player.toggleRepeat()
                }
                Spacer(minLength: 0)
            }
        }
    }

    private func toggle(_ label: String, systemImage: String, isOn: Bool, size: CGFloat = 40, action: @escaping () -> Void) -> some View {
        GlassCircleButton(
            label: label,
            systemImage: systemImage,
            size: size,
            iconSize: 17,
            color: isOn ? Palette.accent : .white.opacity(0.6),
            persistent: isOn,
            action: action
        )
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityIdentifier("nowPlaying\(label)")
    }

    /// Flutter `NowPlayingBottomActions` (glass). Phones only: the Duo has its rail (C84).
    private var bottomActions: some View {
        let idle = Color.white.opacity(0.7)
        return HStack(spacing: 0) {
            Spacer(minLength: 0)
            RoutePickerButton()
                .frame(width: 38, height: 38)
                .accessibilityIdentifier("airPlay")
            Spacer(minLength: 0)
            GlassCircleButton(label: "Lyrics", systemImage: "quote.bubble", size: 44, iconSize: 19, color: idle, persistent: page == 1) {
                go(toPage: page == 1 ? 0 : 1)
            }
            .accessibilityIdentifier("nowPlayingLyrics")
            Spacer(minLength: 0)
            GlassCircleButton(label: "Queue", systemImage: "list.bullet", size: 44, iconSize: 19, color: idle, persistent: page == 2) {
                go(toPage: page == 2 ? 0 : 2)
            }
            .accessibilityIdentifier("nowPlayingQueue")
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 32)
        .padding(.vertical, 12)
    }

    // MARK: Loading

    /// Flutter `_fetchLyrics`, for each new song. The page goes straight to its spinner; Flutter
    /// leaves the last song's lines up until the new ones arrive.
    private func loadLyrics(for key: LoadKey) async {
        guard let song = player.currentSong else {
            lyrics = []
            lyricsSongID = nil
            lyricsLoadedFor = nil
            return
        }
        // Back online, a song whose lyrics were found keeps them; only one with none asks again.
        if lyricsSongID == song.id, lyrics?.isEmpty == false { return }
        lyrics = nil
        lyricsSongID = song.id
        lyricsLoadedFor = nil
        // A downloaded song's saved lyrics first; offline, nothing else (C10).
        let saved = downloads.savedLyrics(songID: song.id)
        let loader = LyricsLoader(client: account.client, lrclib: .shared, usesLRCLib: { LyricsSettings.usesLRCLib }, saved: { _ in saved })
        let lines = await loader.lines(songID: song.id, artist: song.artist, title: song.title)
        guard !Task.isCancelled else { return }
        lyrics = lines
        lyricsLoadedFor = key
    }

    // MARK: The cover

    /// Keeps the last cover showing until the new one is ready.
    private func loadCover() async {
        // (The placeholder, like the last cover, stays up until the new one has loaded or failed.)
        guard let url = NowPlayingCovers.url(for: player.currentSong?.coverArt, client: account.client) else {
            cover = nil
            tinyCover = nil
            // A cover with no address (offline, not downloaded) shows the placeholder, as the mini-player does.
            coverFailed = player.currentSong?.coverArt != nil
            return
        }
        let image = await ArtworkCache.shared.image(url: url, maxPixel: NowPlayingCovers.coverPixels)
        guard !Task.isCancelled else { return }
        cover = image
        coverFailed = image == nil
        let tiny = await ArtworkCache.shared.image(url: url, maxPixel: NowPlayingCovers.backdropPixels)
        guard !Task.isCancelled else { return }
        tinyCover = tiny
    }
}

private extension View {
    /// One page of the three: the whole screen's width, with landscape's margins inside it.
    func pageFrame(_ proxy: GeometryProxy, insets: EdgeInsets) -> some View {
        padding(.leading, insets.leading)
            .padding(.trailing, insets.trailing)
            .frame(width: proxy.size.width + insets.leading + insets.trailing, height: proxy.size.height)
    }
}

/// Reports a piece's frame where the swipe to the right beside the app doesn't start (C89).
private struct SplitSwipeGuard: ViewModifier {
    let kind: PlayerOpening.SwipeGuard
    let transition: PlayerOpening?

    func body(content: Content) -> some View {
        content.onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
            transition?.swipeGuards[kind] = frame
        }
    }
}

private extension View {
    func keepsSplitSwipe(_ kind: PlayerOpening.SwipeGuard, _ transition: PlayerOpening?) -> some View {
        modifier(SplitSwipeGuard(kind: kind, transition: transition))
    }
}

/// Beside the app, now playing takes touches on its own area and on nothing it draws past it (C104 part 2).
///
/// C109 (1.1.1 (9): in split view the right side's buttons didn't work). The shape was the view's own
/// frame, which is its safe area: it stopped where the Duo's strip begins, and a content shape limits what everything
/// inside takes too. The rail (Shuffle, Repeat, Lyrics, Queue, AirPlay, ⋯) stands in that strip, so a tap on it
/// went past the page to the root (touch log: hits at 636 pt reached the root's host, at 556 pt the page). The shape
/// now reaches over the view's safe area to its area's edges, the strip included; beside the app the leading inset is
/// 0 (it starts at the hinge), so it still takes nothing over the app's half.
private struct OwnFrameTakesTouches: ViewModifier {
    let isOn: Bool
    @State private var reach = EdgeInsets()

    @ViewBuilder
    func body(content: Content) -> some View {
        if isOn {
            content
                .contentShape(OwnArea(reach: reach))
                .onGeometryChange(for: EdgeInsets.self) { $0.safeAreaInsets } action: { reach = $0 }
        } else {
            content
        }
    }
}

/// The view's frame grown by `reach` on each side (its safe area's insets): the area the view lays itself out in.
nonisolated private struct OwnArea: Shape {
    var reach: EdgeInsets

    func path(in rect: CGRect) -> Path {
        Path(CGRect(
            x: rect.minX - reach.leading,
            y: rect.minY - reach.top,
            width: rect.width + reach.leading + reach.trailing,
            height: rect.height + reach.top + reach.bottom
        ))
    }
}
