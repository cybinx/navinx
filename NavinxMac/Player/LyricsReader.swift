import AppCore
import Lyrics
import PlaybackKit
import SubsonicKit
import SwiftUI
// `translationTask` hands its non-Sendable session to a main-actor closure (the iPhone's note in `LyricsPage`).
@preconcurrency import Translation

/// The iPhone's lyrics page (`LyricsPage`) for the pane, the full player and the mini player: a spinner, "No lyrics
/// available", or the lines following the song, the current one lit, a click on a synced line going there. `ink`
/// is white over the full player's dark backdrop and the primary colour in the pane (which follows the theme).
struct LyricsReader: View {
    var ink: Color = .primary
    /// The lines' size: the iPhone's 24 in the full player, smaller in the pane and the mini player.
    var fontSize: CGFloat = 24

    @Environment(LyricsFeed.self) private var feed
    @Environment(PlayerModel.self) private var player
    @Environment(AccountModel.self) private var account
    @AppStorage(LyricsSettings.lrclibFallback) private var lyricsLookupAnswer: Bool?
    @State private var translation = LyricsTranslationModel.shared
    @State private var viewer = UUID()
    @State private var showsLookupQuestion = false

    /// D179: the current song's lyrics loaded online and empty, never answered.
    private var wantsLookupQuestion: Bool {
        let key = LyricsFeed.Key(id: player.currentSong?.id, isOnline: account.client != nil, reload: feed.reloads)
        return LyricsLookupPermission.asks(
            answer: lyricsLookupAnswer,
            isLyricsPageShowing: true,
            lines: feed.lines,
            linesAreForCurrentSong: key.id != nil && feed.loadedFor == key,
            isOnline: key.isOnline
        )
    }

    var body: some View {
        Group {
            if let lines = feed.lines, !lines.isEmpty, feed.songID == player.currentSong?.id {
                LyricsLines(
                    timeline: LyricsTimeline(lines: lines),
                    translations: translation.isLit ? translation.translations : [:],
                    ink: ink,
                    fontSize: fontSize
                )
                .id(feed.songID)
            } else if feed.lines == nil {
                ProgressView()
                    .controlSize(.large)
                    .tint(ink)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityLabel("Loading lyrics")
            } else {
                Text("No lyrics available")
                    .font(.system(size: 16))
                    .foregroundStyle(ink.opacity(0.7))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .showsLyrics(viewer)
        // Asked once, the first time lyrics show nothing for a song (D179). Either answer is saved.
        .onChange(of: wantsLookupQuestion, initial: true) { _, wants in
            guard wants, !feed.hasAskedLookup else { return }
            feed.hasAskedLookup = true
            showsLookupQuestion = true
        }
        .alert(LyricsLookupPermission.title, isPresented: $showsLookupQuestion) {
            Button(LyricsLookupPermission.allowTitle) {
                lyricsLookupAnswer = true
                feed.reloads += 1
            }
            Button(LyricsLookupPermission.declineTitle, role: .cancel) { lyricsLookupAnswer = false }
        } message: {
            Text(LyricsLookupPermission.message)
        }
        // The system's language download, when the Translate button asks for one (C38), from one view only.
        .translationTask(feed.viewers.first == viewer ? translation.downloadRequest : nil) { session in
            do {
                try await session.prepareTranslation()
                translation.downloadFinished(succeeded: true)
            } catch {
                translation.downloadFinished(succeeded: false)
            }
        }
    }
}

/// The Translate button (C38), where the lyrics show and they can be translated here.
struct TranslateButton: View {
    var ink: Color = .primary
    @State private var translation = LyricsTranslationModel.shared

    var body: some View {
        if translation.showsButton {
            Button("Translate", systemImage: "translate") { translation.toggle() }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .foregroundStyle(translation.isLit ? Palette.accent : ink)
                .accessibilityValue(translation.isLit ? "On" : "Off")
                .help("Translate")
        }
    }
}

/// Flutter `LyricsListView` (the iPhone's `LyricsList`): follows the song, centring the current line. A scroll by
/// hand holds that off for 4 seconds; a click on a synced line goes there.
private struct LyricsLines: View {
    let timeline: LyricsTimeline
    let translations: [Int: String]
    let ink: Color
    let fontSize: CGFloat

    @Environment(PlayerModel.self) private var player
    @AppStorage(LyricsSettings.alignment) private var alignment = "left"
    @AppStorage(LyricsSettings.softensOtherLines) private var softensOtherLines = false
    @AppStorage(LyricsSettings.glowsCurrentLine) private var glowsCurrentLine = true
    @State private var isScrollingByHand = false
    @State private var resumeTask: Task<Void, Never>?

    var body: some View {
        let time = player.position
        let moment = timeline.moment(at: time)
        GeometryReader { outer in
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(timeline.items) { item in
                            row(item, moment: moment, time: time).id(item.id)
                        }
                    }
                    .padding(.vertical, outer.size.height / 2)
                }
                .scrollIndicators(.hidden)
                .onScrollPhaseChange { old, new in
                    if new == .interacting || new == .decelerating || old == .interacting || old == .decelerating {
                        scrolledByHand(proxy)
                    }
                }
                .onChange(of: moment.item) { _, item in
                    pageNote("lyrics line \(item.map(String.init) ?? "none") at \(Int(time))s")
                    if !isScrollingByHand { scroll(proxy, to: item, animated: true) }
                }
                .onChange(of: translations) {
                    if !isScrollingByHand { scroll(proxy, to: moment.item, animated: true) }
                }
                .onAppear { scroll(proxy, to: moment.item, animated: false) }
                .onDisappear { resumeTask?.cancel() }
            }
        }
    }

    @ViewBuilder
    private func row(_ item: LyricsTimeline.Item, moment: LyricsTimeline.Moment, time: TimeInterval) -> some View {
        switch item.kind {
        case .interlude:
            InterludeDots(timeLeft: item.end - time, ink: ink)
                .padding(.horizontal, 20)
                .padding(.vertical, 10)
        case .line(let line, let index):
            LyricLineView(
                text: line.text,
                translation: translations[index],
                state: timeline.state(ofLine: index, item: item, at: moment, time: time),
                distance: timeline.distance(ofLine: index, at: moment),
                isCentered: alignment == "center",
                blursUnfocused: softensOtherLines,
                glows: glowsCurrentLine,
                ink: ink,
                fontSize: fontSize
            )
            .contentShape(.rect)
            .onTapGesture { clicked(line) }
            .accessibilityAddTraits(timeline.isUnsynced ? [] : .isButton)
            .accessibilityAction { clicked(line) }
        }
    }

    /// With no timings to go to, a click does nothing (D41).
    private func clicked(_ line: LyricLine) {
        guard !timeline.isUnsynced else { return }
        player.seek(to: line.start)
        resumeTask?.cancel()
        isScrollingByHand = false
    }

    private func scrolledByHand(_ proxy: ScrollViewProxy) {
        isScrollingByHand = true
        resumeTask?.cancel()
        resumeTask = Task {
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            isScrollingByHand = false
            scroll(proxy, to: timeline.moment(at: player.position).item, animated: true)
        }
    }

    private func scroll(_ proxy: ScrollViewProxy, to item: Int?, animated: Bool) {
        guard let item else { return }
        withAnimation(animated ? .timingCurve(0.215, 0.61, 0.355, 1, duration: 0.6) : nil) {
            proxy.scrollTo(item, anchor: .center)
        }
    }
}

/// Flutter `LyricsLineWidget` (the iPhone's `LyricLineView`), with its translation under it (C38).
/// D396: laid out the same whether to come, current or past. Every line has the current line's weight, line spacing
/// and room; only its strength, glow, blur and scale change, which move nothing.
private struct LyricLineView: View {
    let text: String
    let translation: String?
    let state: LyricsTimeline.LineState
    let distance: Int
    let isCentered: Bool
    let blursUnfocused: Bool
    let glows: Bool
    let ink: Color
    let fontSize: CGFloat

    private var opacity: Double {
        switch state {
        case .past: 0.35
        case .current: 1
        case .future: 0.30
        }
    }

    private var blur: CGFloat {
        guard blursUnfocused, state == .future else { return 0 }
        return min(max(CGFloat(distance) * 0.8, 0), 3)
    }

    var body: some View {
        let isCurrent = state == .current
        VStack(alignment: isCentered ? .center : .leading, spacing: 6) {
            Text(text)
                .font(.system(size: fontSize, weight: .heavy))
                .lineSpacing(fontSize * 0.27)
            if let translation {
                Text(translation)
                    .font(.system(size: fontSize * 0.71, weight: .semibold))
                    .lineSpacing(3)
                    .opacity(0.6)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.3), value: translation)
        .accessibilityElement(children: .combine)
        .accessibilityValue(isCurrent ? "Current line" : "")
        .multilineTextAlignment(isCentered ? .center : .leading)
        .foregroundStyle(ink.opacity(opacity))
        .shadow(color: ink.opacity(isCurrent && glows ? 0.6 : 0), radius: 8)
        .blur(radius: blur)
        .frame(maxWidth: .infinity, alignment: isCentered ? .center : .leading)
        .scaleEffect(isCurrent ? 1.05 : 1, anchor: isCentered ? .center : .leading)
        .padding(.vertical, 13)
        .padding(.horizontal, 20)
        .animation(.timingCurve(0.34, 1.56, 0.64, 1, duration: 0.25), value: isCurrent)
        .animation(.easeOut(duration: 0.3), value: opacity)
    }
}

/// Flutter `InterludeDotsWidget`: pulsing dots, going out one by one as the next line nears. Their room stays once
/// they are out (D396), or every line under them would jump up a second before the next one.
private struct InterludeDots: View {
    let timeLeft: TimeInterval
    let ink: Color

    var body: some View {
        let visible = LyricsTimeline.visibleDots(timeLeft: timeLeft)
        // (A stack, not a group: an empty group takes no room, whatever frame it's given.)
        ZStack(alignment: .leading) {
            if visible > 0 {
                TimelineView(.animation) { context in
                    let cycle = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1)
                    HStack(spacing: 14) {
                        ForEach(0..<3, id: \.self) { index in
                            if index < visible { dot(phase: (cycle + Double(index) * 0.33).truncatingRemainder(dividingBy: 1)) }
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 40, maxHeight: 40, alignment: .leading)
        .animation(.easeInOut(duration: 0.5), value: visible)
        .accessibilityHidden(true)
    }

    private func dot(phase: Double) -> some View {
        let wave = (0.5 - 0.5 * abs(1 - phase * 2)) * 2
        return Circle()
            .fill(ink.opacity(0.3 + 0.7 * wave))
            .frame(width: 10, height: 10)
            .scaleEffect(0.7 + 0.8 * wave)
    }
}

/// Flutter `_buildLiveLyricPill` (the iPhone's `CurrentLineCapsule`, C11's switch, off by default): the current
/// line under the full player's cover; a click shows the lyrics beside it.
struct CurrentLineCapsule: View {
    let onClick: () -> Void

    @Environment(LyricsFeed.self) private var feed
    @Environment(PlayerModel.self) private var player

    var body: some View {
        if let lines = feed.lines, feed.songID == player.currentSong?.id,
           let text = LyricsTimeline.activeLine(in: lines, at: player.position)?.text.trimmingCharacters(in: .whitespacesAndNewlines),
           !text.isEmpty {
            Button(action: onClick) {
                HStack(spacing: 8) {
                    Image(systemName: "quote.bubble.fill")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Palette.accent.opacity(0.95))
                        .frame(width: 23, height: 23)
                        .background(Palette.accent.opacity(0.25), in: .circle)
                    Text(text)
                        .id(text)
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .transition(.opacity.combined(with: .offset(y: 4)))
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.4))
                }
                .animation(.easeOut(duration: 0.25), value: text)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            .appGlass(in: .capsule, interactive: true)
        }
    }
}
