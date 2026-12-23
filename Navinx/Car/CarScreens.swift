import AppCore
import CarPlay
import os
import SharedKit
import UIKit

/// The car's screens while a car is connected (C71 part C): Apple's templates filled from `CarContent`.
/// Knows nothing of Navinx's models: only the content and its values. Made by `CarSceneDelegate` on
/// connect, stopped on disconnect; it holds the interface controller only in between.
///
/// - The root: a tab bar of the content's tabs, each a list of its page; for any state but ready, one
///   list with the state's line and nothing to tap (`CarScreenRules.root(for:)`).
/// - A row that opens pushes its page once it is loaded (the car spins on the row until then); a row that
///   plays plays, then shows Now Playing; an answer that can't play is an alert with one "OK".
/// - Changes fill the pages on screen again in place, so the driver's place is kept; only a change of what
///   the root shows (tabs or a line) builds it again. A new song only moves the playing marks (N109).
/// - Now Playing: shuffle, the heart, repeat; Up Next opens the queue.
final class CarScreens: NSObject {
    private let interface: CPInterfaceController
    private let content: any CarContent
    /// What the root shows now; nil before the first build.
    private var root: CarScreenRules.Root?
    /// The pages on screen: the tabs' and the ones pushed on them (pruned to the car's stack).
    private var pages: [ShownPage] = []
    private var listening: Task<Void, Never>?
    private var arrivals: Task<Void, Never>?
    /// The song the marks were last moved to.
    private var markedSongID: String?
    private var covers: [CarCover: UIImage] = [:]
    private var coverLoads: [CarCover: Task<UIImage?, Never>] = [:]

    /// A page on screen, so it can be filled again in place.
    private final class ShownPage {
        let template: CPListTemplate
        let destination: CarDestination
        let limits: CarLimits
        let isTab: Bool
        var filling: Task<Void, Never>?
        /// What it shows, and its songs' rows as the car has them, for the playing mark.
        var page: CarPage?
        var songItems: [(row: CarRow, item: CPListItem)] = []

        init(template: CPListTemplate, destination: CarDestination, limits: CarLimits, isTab: Bool) {
            self.template = template
            self.destination = destination
            self.limits = limits
            self.isTab = isTab
        }
    }

    /// Covers kept at most (small images, a few tens of kilobytes each), then all let go.
    private static let coversKept = 200

    init(interface: CPInterfaceController, content: any CarContent) {
        self.interface = interface
        self.content = content
    }

    // MARK: - Connect and disconnect

    func start() {
        markedSongID = content.currentSongID
        setUpNowPlaying()
        buildRoot()
        let changes = content.changes()
        listening = Task { [weak self] in
            for await change in changes {
                self?.handle(change)
            }
        }
        // A cover that came after the server's stand-in is loaded the next time a row shows it (N110).
        arrivals = Task { [weak self] in
            for await id in NotificationCenter.default.notifications(named: CoverArrivals.notification).map({ $0.object as? String }) {
                self?.covers = self?.covers.filter { $0.key.id != id } ?? [:]
            }
        }
    }

    func stop() {
        listening?.cancel()
        listening = nil
        arrivals?.cancel()
        arrivals = nil
        for page in pages { page.filling?.cancel() }
        pages = []
        for load in coverLoads.values { load.cancel() }
        coverLoads = [:]
        covers = [:]
        CPNowPlayingTemplate.shared.remove(self)
    }

    // MARK: - The root

    private func buildRoot() {
        for page in pages { page.filling?.cancel() }
        pages = []
        let root = CarScreenRules.root(for: content.state)
        self.root = root
        switch root {
        case .tabs:
            let tabs = CarScreenRules.tabs(content.tabs(), maximum: CPTabBarTemplate.maximumTabCount)
            guard !tabs.isEmpty else {
                setRoot(CPListTemplate(title: nil, sections: []))
                return
            }
            let limits = CarScreenRules.limits(items: Int(CPListTemplate.maximumItemCount),
                                               sections: Int(CPListTemplate.maximumSectionCount), stackCount: 1)
            let lists = tabs.map { tab in
                let list = CPListTemplate(title: tab.title, sections: [])
                list.tabTitle = tab.title
                list.tabImage = UIImage(systemName: tab.symbol)
                list.showsSpinnerWhileEmpty = true
                pages.append(ShownPage(template: list, destination: tab.destination, limits: limits, isTab: true))
                return list
            }
            setRoot(CPTabBarTemplate(templates: lists))
            for page in pages { fill(page) }
        case .line(let line, let spinner):
            let list = CPListTemplate(title: nil, sections: [])
            list.emptyViewTitleVariants = [line]
            list.showsSpinnerWhileEmpty = spinner
            setRoot(list)
        }
    }

    /// With a completion, always: without one, a failure throws an exception (the headers).
    private func setRoot(_ template: CPTemplate) {
        interface.setRootTemplate(template, animated: false) { _, _ in }
    }

    // MARK: - Changes

    private func handle(_ change: CarChange) {
        switch change {
        case .state:
            // Ready to ready (online to offline and back): the same tabs, filled again in place.
            if root == .tabs, CarScreenRules.root(for: content.state) == .tabs {
                refill(on: change)
            } else {
                buildRoot()
            }
            updateNowPlayingButtons()
        case .library:
            refill(on: change)
            // Online or offline: whether the playing song's album can still be opened.
            updateAlbumLine()
        case .queue:
            refill(on: change)
        case .song:
            let songID = content.currentSongID
            let songMoved = songID != markedSongID
            markedSongID = songID
            refill(on: change, songMoved: songMoved)
            for page in pages { moveMarks(on: page) }
            updateNowPlayingButtons()
        }
    }

    private func refill(on change: CarChange, songMoved: Bool = false) {
        prunePages()
        for page in pages where CarScreenRules.refills(page.destination, on: change, songMoved: songMoved, shown: page.page) { fill(page) }
    }

    /// The playing mark on the rows already there: nothing is asked for.
    private func moveMarks(on page: ShownPage) {
        for (row, item) in page.songItems {
            let isPlaying = CarScreenRules.isPlaying(row, currentSongID: content.currentSongID)
            if item.isPlaying != isPlaying { item.isPlaying = isPlaying }
        }
    }

    /// Pushed pages the driver has gone back from are let go.
    private func prunePages() {
        let stack = interface.templates
        pages.removeAll { page in
            let gone = !page.isTab && !stack.contains { $0 === page.template }
            if gone { page.filling?.cancel() }
            return gone
        }
    }

    // MARK: - A page

    private func fill(_ page: ShownPage) {
        page.filling?.cancel()
        page.filling = Task { [weak self, weak page] in
            guard let self, let page else { return }
            let content = await self.content.page(page.destination, limits: page.limits)
            guard !Task.isCancelled, CarScreenRules.replaces(page.page, with: content) else { return }
            self.show(content, in: page)
        }
    }

    private func show(_ page: CarPage, in shown: ShownPage) {
        let page = CarScreenRules.cut(page, to: shown.limits)
        shown.template.emptyViewTitleVariants = CarScreenRules.emptyLine(of: page).map { [$0] } ?? []
        shown.template.showsSpinnerWhileEmpty = false
        shown.page = page
        shown.songItems = []
        shown.template.updateSections(page.sections.map { section in
            CPListSection(items: section.rows.map { item(for: $0, in: shown) }, header: section.title,
                          sectionIndexTitle: nil)
        })
        // The song may have changed while the page was on its way.
        moveMarks(on: shown)
    }

    private func item(for row: CarRow, in page: ShownPage) -> CPListItem {
        let marks = CarScreenRules.marks(for: row, screensLeft: page.limits.screensLeft)
        let image: UIImage? = if let cover = row.cover {
            covers[cover] ?? UIImage(systemName: "music.note")
        } else {
            row.symbol.flatMap { UIImage(systemName: $0) }
        }
        let item = CPListItem(text: row.title, detailText: row.subtitle, image: image, accessoryImage: nil,
                              accessoryType: marks.disclosure ? .disclosureIndicator : .none)
        item.isPlaying = marks.playing
        item.isEnabled = marks.enabled
        if row.songID != nil { page.songItems.append((row, item)) }
        let limits = page.limits
        item.handler = { [weak self] _, completion in
            guard let self else { return completion() }
            Task {
                await self.select(row, limits: limits)
                completion()
            }
        }
        if let cover = row.cover, covers[cover] == nil {
            Task { [weak self, weak item] in
                guard let image = await self?.image(for: cover) else { return }
                item?.setImage(image)
            }
        }
        return item
    }

    /// One load per cover, however many rows show it; kept once loaded.
    private func image(for cover: CarCover) async -> UIImage? {
        if let image = covers[cover] { return image }
        if let load = coverLoads[cover] { return await load.value }
        let content = content
        let pixels = coverPixels
        let load = Task { await content.cover(cover, pixels: pixels) }
        coverLoads[cover] = load
        let image = await load.value
        coverLoads[cover] = nil
        if let image {
            if covers.count >= Self.coversKept { covers = [:] }
            covers[cover] = image
        }
        return image
    }

    /// A row's image at the car's own scale (the headers: not the phone's).
    private var coverPixels: Int {
        let size = CPListItem.maximumImageSize
        let scale = interface.carTraitCollection.displayScale
        return Int((max(size.width, size.height) * (scale > 0 ? scale : 2)).rounded(.up))
    }

    // MARK: - A tap

    private func select(_ row: CarRow, limits: CarLimits) async {
        switch row.action {
        case .open(let destination):
            await open(destination, from: limits)
        case .play(let command):
            await play(command)
        }
    }

    /// Loads the page, then pushes it, with one screen less left; nothing when no screen is left.
    private func open(_ destination: CarDestination, from limits: CarLimits) async {
        guard let limits = CarScreenRules.limitsForPush(from: limits, stackCount: interface.templates.count)
        else { return }
        let page = await content.page(destination, limits: limits)
        let list = CPListTemplate(title: page.title, sections: [])
        let shown = ShownPage(template: list, destination: destination, limits: limits, isTab: false)
        show(page, in: shown)
        prunePages()
        pages.append(shown)
        _ = try? await interface.pushTemplate(list, animated: true)
    }

    private func play(_ command: CarPlayCommand) async {
        do {
            try await content.perform(command)
        } catch {
            carLog.error("car: a row couldn't play (\(String(describing: error), privacy: .public))")
            await showAlert(error)
            return
        }
        await showNowPlaying()
    }

    /// As the headers say: after a playable row, the shared Now Playing. Already in the stack (Up Next was
    /// opened from it), back to it.
    private func showNowPlaying() async {
        let nowPlaying = CPNowPlayingTemplate.shared
        let stack = interface.templates
        if stack.last === nowPlaying { return }
        if stack.contains(where: { $0 === nowPlaying }) {
            _ = try? await interface.pop(to: nowPlaying, animated: true)
        } else {
            _ = try? await interface.pushTemplate(nowPlaying, animated: true)
        }
    }

    /// The answer's own message and one "OK" (one alert at a time: an earlier one goes first).
    private func showAlert(_ answer: IntentAnswer) async {
        let ok = CPAlertAction(title: CarScreenRules.alertButton, style: .cancel) { [weak self] _ in
            self?.interface.dismissTemplate(animated: true) { _, _ in }
        }
        let alert = CPAlertTemplate(titleVariants: [answer.message], actions: [ok])
        if interface.presentedTemplate != nil {
            _ = try? await interface.dismissTemplate(animated: false)
        }
        _ = try? await interface.presentTemplate(alert, animated: true)
    }

    // MARK: - Now Playing

    private func setUpNowPlaying() {
        let nowPlaying = CPNowPlayingTemplate.shared
        nowPlaying.isUpNextButtonEnabled = true
        nowPlaying.upNextTitle = CarScreenRules.upNextTitle
        nowPlaying.add(self)
        updateNowPlayingButtons()
    }

    /// Shuffle, the heart, repeat: the phone's shuffle and repeat at the two ends, the heart between.
    /// Shuffle and repeat show the modes `SystemMediaBridge` publishes to the remote command center; a tap
    /// calls the button's handler (the headers say no more), which changes the mode through the content.
    /// Also the album line, which follows the playing song.
    private func updateNowPlayingButtons() {
        let heart = CPNowPlayingImageButton(
            image: UIImage(systemName: content.isCurrentSongFavorite ? "heart.fill" : "heart") ?? UIImage()
        ) { [weak self] _ in
            Task { await self?.toggleFavorite() }
        }
        let shuffle = CPNowPlayingShuffleButton { [weak self] _ in
            Task { await self?.perform(.toggleShuffle) }
        }
        let repeatButton = CPNowPlayingRepeatButton { [weak self] _ in
            Task { await self?.perform(.cycleRepeat) }
        }
        CPNowPlayingTemplate.shared.updateNowPlayingButtons([shuffle, heart, repeatButton])
        updateAlbumLine()
    }

    /// The album line opens the playing song's album, when the content says it can be opened.
    private func updateAlbumLine() {
        CPNowPlayingTemplate.shared.isAlbumArtistButtonEnabled = content.currentSongAlbum != nil
    }

    /// Now Playing's own commands: an answer that can't is the alert.
    private func perform(_ command: CarPlayCommand) async {
        do {
            try await content.perform(command)
        } catch {
            await showAlert(error)
        }
    }

    private func toggleFavorite() async {
        await perform(.toggleFavorite)
        updateNowPlayingButtons()
    }

    /// The limits of the screen on top, for a page opened from Now Playing.
    private var topLimits: CarLimits {
        CarScreenRules.limits(items: Int(CPListTemplate.maximumItemCount),
                              sections: Int(CPListTemplate.maximumSectionCount),
                              stackCount: interface.templates.count)
    }
}

extension CarScreens: @preconcurrency CPNowPlayingTemplateObserver {
    func nowPlayingTemplateUpNextButtonTapped(_ nowPlayingTemplate: CPNowPlayingTemplate) {
        let limits = topLimits
        Task { await open(.queue, from: limits) }
    }

    /// The playing song's album, when a screen is left (`open` does nothing without one).
    func nowPlayingTemplateAlbumArtistButtonTapped(_ nowPlayingTemplate: CPNowPlayingTemplate) {
        guard let album = content.currentSongAlbum else { return }
        let limits = topLimits
        Task { await open(album, from: limits) }
    }
}
