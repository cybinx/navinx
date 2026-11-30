import XCTest

/// C104 (D280, the owner's notes on 1.1.1 (6)): each bug reproduced first, then kept fixed. Signed in already to a
/// made-up local server (`DuoWalkUITests/testSignIn`), on a throwaway iPhone Duo.
///
/// - The split's stand-in (`TEST_RUNNER_NAVINX_STANDIN=1`: the cover display turned and made to split, with the
///   inner display's size classes): `testSwipeRightAfterLeavingTheApp`, `testFullScreenPullsDownIntoTheMiniPlayer`,
///   `testClosesForAFilm`.
/// - The cover display upright (`TEST_RUNNER_NAVINX_DUO=1`): `testCircleKeepsItsPlaceAfterLeavingTheApp`,
///   `testCircleKeepsClearOfTheKeyboard`.
/// `TEST_RUNNER_NAVINX_ARGS`: more launch arguments, separated by spaces (an accent, a theme, the debug logs).
final class DuoFixUITests: XCTestCase {
    private var app: XCUIApplication!

    private static let standIn = ["-UITestHinge", "open", "-UITestOrientation", "left", "-UITestSplitOnCover", "-UITestInnerTraits"]

    private var bar: XCUIElement { app.descendants(matching: .any)["nowPlayingFullScreenBar"] }
    private var mini: XCUIElement { app.staticTexts["playerBarTitle"] }
    private var circle: XCUIElement { app.buttons["duoPlayerBarCircle"] }

    /// D280 (4): after the app is left and come back to, a swipe right still closes split view to the side (into the
    /// circle), from the middle's grabber and from the page.
    @MainActor
    func testSwipeRightAfterLeavingTheApp() throws {
        try launchStandIn()
        let window = app.windows.firstMatch
        let frame = window.frame
        for (step, leave) in [("home", leaveByHome), ("another-app", leaveForAnotherApp)] {
            openSplit(step)
            mark("leave-\(step)")
            leave()
            mark("back-\(step)")
            app.activate()
            sleep(4)
            XCTAssert(bar.exists, "\(step): split view should still be open after coming back")
            mark("grabber-right-\(step)")
            let handle = bar.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5))
            handle.press(forDuration: 0.05, thenDragTo: handle.withOffset(CGVector(dx: (frame.maxX - bar.frame.minX) * 0.7, dy: 0)),
                         withVelocity: .fast, thenHoldForDuration: 0)
            still()
            XCTAssert(bar.waitForNonExistence(timeout: 6), "\(step): a swipe right from the grabber should close split view")
            XCTAssert(circle.waitForExistence(timeout: 4), "\(step): and land it in the circle")

            openSplit("\(step)-2")
            leave()
            app.activate()
            sleep(4)
            mark("page-right-\(step)")
            let start = onPlayer(window)
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: frame.width * 0.26, dy: 0)), withVelocity: .fast, thenHoldForDuration: 0)
            still()
            XCTAssert(bar.waitForNonExistence(timeout: 6), "\(step): a swipe right on the page should close split view")
            XCTAssert(circle.waitForExistence(timeout: 4), "\(step): and land it in the circle")
            // Back to the mini-player for the next round: the top of the page unfolds the circle.
            unfold()
        }
        syncEnd()
    }

    /// D280 (5): the player over the whole inner display closes into the mini-player with a swipe down.
    @MainActor
    func testFullScreenPullsDownIntoTheMiniPlayer() throws {
        try launchStandIn()
        let window = app.windows.firstMatch
        openSplit("open")
        mark("full-on")
        bar.tap()
        sleep(3)
        mark("pull-down")
        // (On the title, right of the hinge in full screen.)
        let title = app.staticTexts["nowPlayingTitle"]
        let grip = title.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        grip.press(forDuration: 0.05, thenDragTo: grip.withOffset(CGVector(dx: 0, dy: 260)), withVelocity: .fast, thenHoldForDuration: 0)
        still()
        XCTAssert(bar.waitForNonExistence(timeout: 6), "a swipe down in full screen should close the player")
        XCTAssert(mini.waitForExistence(timeout: 6) && mini.isHittable, "into the mini-player")
        XCTAssertFalse(circle.exists, "not the circle")
        syncEnd()
    }

    /// For films and the per-frame logs (D280 (1), (2), (3), (6)): split view opened by a tap, closed by a pull down
    /// held a moment (the page pulled away from the display's edges under the finger), opened, closed by a swipe
    /// right; then the same from the Library tab.
    @MainActor
    func testClosesForAFilm() throws {
        try launchStandIn()
        let window = app.windows.firstMatch
        let frame = window.frame
        for tab in ["Home", "Library"] {
            if tab != "Home" {
                mark("tab-\(tab)")
                app.hittableTab(tab)?.tap()
                sleep(2)
            }
            openSplit("open-\(tab)")
            mark("pull-held-\(tab)")
            let grip = onPlayer(window)
            grip.press(forDuration: 0.05, thenDragTo: grip.withOffset(CGVector(dx: 0, dy: 60)), withVelocity: .slow, thenHoldForDuration: 1.0)
            still()
            if bar.exists {
                mark("pull-close-\(tab)")
                grip.press(forDuration: 0.05, thenDragTo: grip.withOffset(CGVector(dx: 0, dy: 260)), withVelocity: .fast, thenHoldForDuration: 0)
                still()
            }
            XCTAssert(bar.waitForNonExistence(timeout: 6), "\(tab): the pull down should close split view")
            sleep(1)
            openSplit("open-2-\(tab)")
            mark("swipe-close-\(tab)")
            grip.press(forDuration: 0.05, thenDragTo: grip.withOffset(CGVector(dx: frame.width * 0.26, dy: 0)), withVelocity: .fast, thenHoldForDuration: 0)
            still()
            XCTAssert(bar.waitForNonExistence(timeout: 6), "\(tab): the swipe right should close split view")
            sleep(1)
            unfold()
        }
        syncEnd()
    }

    /// D280 (7): Settings' tabs stand in the far right column. For a film: Settings opened beside the open player
    /// (the column at Settings' own edge there), a tab chosen in it, then split view closed by a swipe, the column
    /// going into the strip with Settings' edge; and a tab chosen there.
    @MainActor
    func testSettingsColumnBesideThePlayer() throws {
        // (Both opened by the debug arguments: XCUITest's taps on the gear in the half's own bar did nothing here,
        // by its name or by its place, and on History beside it neither; whether a finger's do is for the Duo.)
        let env = ProcessInfo.processInfo.environment
        guard env["NAVINX_STANDIN"] != nil else { throw XCTSkip("Not the split's stand-in (TEST_RUNNER_NAVINX_STANDIN)") }
        continueAfterFailure = true
        launch(Self.standIn + ["-UITestOpenPlayer", "-UITestOpenSettings", "-UITestOpenSettingsAfter", "9"] + more(env))
        let window = app.windows.firstMatch
        XCTAssert(bar.waitForExistence(timeout: 30), "split view didn't open")
        let frame = window.frame
        mark("settings")
        let storage = app.buttons["settingsTab-Storage"]
        XCTAssert(storage.waitForExistence(timeout: 20) && storage.isHittable, "the column's tabs should be in reach beside the player")
        sleep(2)
        // Inside Settings' half, at its trailing edge, left of the hinge.
        XCTAssertLessThanOrEqual(storage.frame.maxX, frame.midX + 1, "the column runs under the player")
        XCTAssertGreaterThan(storage.frame.minX, frame.midX - 90, "the column isn't at Settings' trailing edge")
        mark("tab-storage")
        storage.tap()
        sleep(2)
        mark("close")
        let start = onPlayer(window)
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: frame.width * 0.26, dy: 0)), withVelocity: .fast, thenHoldForDuration: 0)
        still()
        XCTAssert(bar.waitForNonExistence(timeout: 6), "the swipe right should close split view")
        sleep(1)
        // In the strip now: the window's last 84 pt.
        let about = app.buttons["settingsTab-About"]
        XCTAssert(about.waitForExistence(timeout: 3) && about.isHittable, "the column's tabs should be in reach in the strip")
        XCTAssertGreaterThanOrEqual(about.frame.minX, frame.maxX - 85, "the column should stand in the strip")
        mark("tab-about")
        about.tap()
        sleep(2)
        syncEnd()
    }

    /// D280 (8): the circle stands in its place above the rail after the app is left and come back to.
    @MainActor
    func testCircleKeepsItsPlaceAfterLeavingTheApp() throws {
        try launchUpright()
        let window = app.windows.firstMatch
        fold(window)
        XCTAssert(circle.waitForExistence(timeout: 8), "two flicks down should fold the mini-player into the circle")
        sleep(2)
        let rest = circle.frame
        for (step, leave) in [("home", leaveByHome), ("another-app", leaveForAnotherApp)] {
            mark("leave-\(step)")
            leave()
            mark("back-\(step)")
            app.activate()
            sleep(4)
            XCTAssert(circle.exists, "\(step): the circle should still be there")
            XCTAssertEqual(circle.frame.midX, rest.midX, accuracy: 1, "\(step): the circle moved across")
            XCTAssertEqual(circle.frame.midY, rest.midY, accuracy: 1, "\(step): the circle moved up or down")
        }
        syncEnd()
    }

    /// D280 (9): the keyboard never covers the circle: it rises clear of it (or, with no room under the strip's
    /// buttons, goes away under the rail), and comes back as the keyboard goes. On the made-up album's page: folded
    /// by two flicks, then "Search in album", whose field takes the keyboard.
    @MainActor
    func testCircleKeepsClearOfTheKeyboard() throws {
        let env = ProcessInfo.processInfo.environment
        guard env["NAVINX_DUO"] != nil, env["NAVINX_STANDIN"] == nil else { throw XCTSkip("Not the iPhone Duo's cover display (TEST_RUNNER_NAVINX_DUO)") }
        continueAfterFailure = true
        launch(["-UITestOpenLink", "navinx://album/al2"] + more(env))
        XCTAssert(app.staticTexts["Invented Song 1"].firstMatch.waitForExistence(timeout: 30), "the album page didn't open")
        sleep(3)
        let window = app.windows.firstMatch
        fold(window)
        XCTAssert(circle.waitForExistence(timeout: 8), "two flicks down should fold the mini-player into the circle")
        sleep(2)
        let rest = circle.frame
        mark("keyboard")
        let search = app.buttons["Search in album"].firstMatch
        XCTAssert(search.waitForExistence(timeout: 3) && search.isHittable, "no Search in album button with the circle out")
        search.tap()
        let keyboard = app.keyboards.firstMatch
        XCTAssert(keyboard.waitForExistence(timeout: 6), "no keyboard")
        sleep(3)
        if circle.exists {
            // (Still out: the page didn't go back to its top.)
            XCTAssertLessThanOrEqual(circle.frame.maxY, keyboard.frame.minY + 1, "the keyboard covers the circle")
            mark("keyboard-away")
            search.tap()
            sleep(3)
            if circle.exists { XCTAssertEqual(circle.frame.midY, rest.midY, accuracy: 1, "the circle should be back in its place") }
        }
        syncEnd()
    }

    /// D279 (4): the album's filter field, for a film on any iPhone (`TEST_RUNNER_NAVINX_FILTER=1`): opened, closed,
    /// opened, a word typed, closed with the list filtered.
    @MainActor
    func testAlbumFilterForAFilm() throws {
        let env = ProcessInfo.processInfo.environment
        guard env["NAVINX_FILTER"] != nil else { throw XCTSkip("For a film of the album's filter (TEST_RUNNER_NAVINX_FILTER)") }
        continueAfterFailure = true
        launch(["-UITestOpenLink", "navinx://album/al2"] + more(env))
        XCTAssert(app.staticTexts["Invented Song 1"].firstMatch.waitForExistence(timeout: 30), "the album page didn't open")
        sleep(3)
        let search = app.buttons["Search in album"].firstMatch
        XCTAssert(search.waitForExistence(timeout: 5), "no Search in album button")
        let field = app.textFields["Filter tracks..."]
        mark("open")
        search.tap()
        still()
        XCTAssert(field.waitForExistence(timeout: 3), "the filter field should show")
        mark("close")
        search.tap()
        still()
        XCTAssertFalse(field.exists, "the filter field should have gone")
        mark("open-2")
        search.tap()
        still()
        field.typeText("3")
        sleep(2)
        mark("close-filtered")
        search.tap()
        still()
        XCTAssertFalse(field.exists, "the filter field should have gone")
        syncEnd()
    }

    // MARK: Part 2 (the owner's notes on 1.1.1 (7))

    /// D282: split view opened with the app's page scrolled down keeps the tabs at full size; they shrink only when
    /// the app's half is scrolled beside the player, and come back at the top. A close lands from both sizes.
    @MainActor
    func testOpenWithThePageScrolledKeepsTheTabsBig() throws {
        try launchStandIn()
        let window = app.windows.firstMatch
        let frame = window.frame
        fold(window)
        XCTAssert(circle.waitForExistence(timeout: 8), "two flicks down should fold the mini-player into the circle")
        sleep(2)
        openSplit("scrolled")
        guard let opened = app.hittableTab("New")?.frame.height else { return XCTFail("no tabs beside the player") }
        func scrollHalf(from: CGFloat, to: CGFloat) {
            window.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: from))
                .press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: to)), withVelocity: .slow, thenHoldForDuration: 0.2)
            still()
        }
        // To the top of the page: the tabs at their full size there, whatever they were.
        mark("to-top")
        for _ in 0..<4 { scrollHalf(from: 0.3, to: 0.75) }
        let whole = app.hittableTab("New")?.frame.height ?? 1
        XCTAssertEqual(opened / whole, 1, accuracy: 0.05, "opened with the page scrolled, the tabs should be at full size")
        mark("scroll-down")
        for _ in 0..<3 where (app.hittableTab("New")?.frame.height ?? 0) > whole * 0.9 { scrollHalf(from: 0.55, to: 0.2) }
        XCTAssertEqual((app.hittableTab("New")?.frame.height ?? 0) / whole, 0.70, accuracy: 0.05, "scrolled down beside the player, the tabs are small")
        mark("close-small")
        let start = onPlayer(window)
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: frame.width * 0.26, dy: 0)), withVelocity: .fast, thenHoldForDuration: 0)
        still()
        XCTAssert(bar.waitForNonExistence(timeout: 6), "the swipe right should close split view with the tabs small")
        sleep(1)
        openSplit("scrolled-2")
        XCTAssertEqual((app.hittableTab("New")?.frame.height ?? 0) / whole, 1, accuracy: 0.05, "opened again with the page still scrolled: full size")
        mark("close-big")
        let again = onPlayer(window)
        again.press(forDuration: 0.05, thenDragTo: again.withOffset(CGVector(dx: frame.width * 0.26, dy: 0)), withVelocity: .fast, thenHoldForDuration: 0)
        still()
        XCTAssert(bar.waitForNonExistence(timeout: 6), "the swipe right should close split view with the tabs big")
        syncEnd()
    }

    /// The owner on 1.1.1 (7): a tap on Library or Search doesn't switch to it (a slide across the tabs does). Each
    /// tab tapped, not dragged, in every state of the split's stand-in: the rail at rest, with the circle out, the
    /// bar beside the player big and small, after the app was left and come back to; then History and the gear in
    /// the half's bar.
    @MainActor
    func testTapsSwitchTabsBesideThePlayer() throws {
        try launchStandIn()
        let window = app.windows.firstMatch
        tapEach(["Library", "Search", "New", "Home"], "rail")
        openSplit("taps")
        tapEach(["Library", "Search", "New", "Home"], "bar-big")
        mark("shrink")
        for _ in 0..<2 {
            window.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.55))
                .press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.2)), withVelocity: .slow, thenHoldForDuration: 0.2)
            still()
        }
        tapEach(["Library", "Home"], "bar-small")
        leaveByHome()
        app.activate()
        sleep(4)
        tapEach(["Library", "Search", "Home"], "bar-after-return")
        // History and the gear, by their places in the half's bar on the stand-in's 678 x 466 pt.
        mark("history")
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.355, dy: 0.105)).tap()
        sleep(3)
        let back = app.buttons["BackButton"].firstMatch
        XCTAssert(back.exists || app.navigationBars.buttons.firstMatch.exists || !app.staticTexts["Jump back in"].isHittable,
                  "a tap on History beside the player should open its page")
        if back.exists, back.isHittable { back.tap() } else { app.hittableTab("Home")?.tap() }
        sleep(2)
        mark("gear")
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.44, dy: 0.105)).tap()
        XCTAssert(app.buttons["settingsTab-Storage"].waitForExistence(timeout: 5), "a tap on the gear beside the player should open Settings")
        syncEnd()
    }

    /// C109 (the owner on 1.1.1 (9): "in Split View the right side buttons don't work"): the player's own controls
    /// beside the app, each tapped (never dragged) and its effect checked, at rest and after the app was left and come
    /// back to.
    @MainActor
    func testPlayerButtonsBesideTheApp() throws {
        try launchStandIn()
        openSplit("buttons")
        tapPlayerButtons("open")
        leaveByHome()
        app.activate()
        sleep(4)
        tapPlayerButtons("after-return")
        syncEnd()
    }

    /// The same buttons in a regular iPhone's full-screen player (`TEST_RUNNER_NAVINX_PHONE=1`), which C109 leaves alone.
    @MainActor
    func testPlayerButtonsOnAPhone() throws {
        let env = ProcessInfo.processInfo.environment
        guard env["NAVINX_PHONE"] != nil else { throw XCTSkip("Not a regular iPhone (TEST_RUNNER_NAVINX_PHONE)") }
        continueAfterFailure = true
        launch(more(env))
        XCTAssert(mini.waitForExistence(timeout: 30), "no mini-player (signed in, with a song?)")
        sleep(2)
        mini.tap()
        XCTAssert(app.buttons["nowPlayingPlayPause"].waitForExistence(timeout: 8), "now playing didn't open")
        sleep(2)
        tapPlayerButtons("phone")
        syncEnd()
    }

    /// Taps Play/Pause, Next, Shuffle, Repeat, Queue and Lyrics in the player's half and checks each did its job.
    @MainActor
    private func tapPlayerButtons(_ state: String) {
        let playPause = app.buttons["nowPlayingPlayPause"]
        XCTAssert(playPause.waitForExistence(timeout: 5), "\(state): no Play/Pause")
        let before = playPause.label
        mark("play-\(state)")
        playPause.tap()
        XCTAssert(becomes(NSPredicate(format: "label != %@", before), playPause, within: 4), "\(state): Play/Pause didn't answer a tap")
        if playPause.label == "Pause" { playPause.tap(); sleep(1) }
        let title = app.staticTexts["nowPlayingTitle"]
        let song = title.label
        mark("next-\(state)")
        app.buttons["nowPlayingNext"].tap()
        XCTAssert(becomes(NSPredicate(format: "label != %@", song), title, within: 5), "\(state): Next didn't answer a tap")
        for toggle in ["nowPlayingShuffle", "nowPlayingRepeat"] {
            let button = app.buttons[toggle]
            let value = (button.value as? String) ?? ""
            mark("\(toggle)-\(state)")
            button.tap()
            XCTAssert(becomes(NSPredicate(format: "value != %@", value), button, within: 4), "\(state): \(toggle) didn't answer a tap")
            // Back as it was (repeat goes off, all, one, off).
            for _ in 0..<3 where ((button.value as? String) ?? "") != value { button.tap(); sleep(1) }
        }
        for page in ["nowPlayingQueue", "nowPlayingLyrics"] {
            mark("\(page)-\(state)")
            app.buttons[page].tap()
            let back = app.buttons.matching(NSPredicate(format: "identifier == 'nowPlayingClose' AND label == 'Back'")).firstMatch
            XCTAssert(back.waitForExistence(timeout: 4), "\(state): \(page) didn't answer a tap")
            // (At its far side: on the stand-in, 466 pt tall, the full-screen bar's touch area reaches up over its
            // near side; the inner display's 669 pt keeps the two apart.)
            if back.exists { back.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap(); sleep(2) }
            XCTAssert(back.waitForNonExistence(timeout: 3), "\(state): Back didn't return to the player's page")
            if bar.exists { XCTAssertEqual(bar.value as? String, "Off", "\(state): full screen came on") }
        }
    }

    /// The same on the cover display upright: the rail at rest, with the circle out, and after a return to the app;
    /// then the player's grabber, whose tap closes it (C91).
    @MainActor
    func testTapsSwitchTabsOnTheCoverDisplay() throws {
        try launchUpright()
        let window = app.windows.firstMatch
        tapEach(["Library", "Search", "New", "Home"], "rail")
        fold(window)
        XCTAssert(circle.waitForExistence(timeout: 8), "two flicks down should fold the mini-player into the circle")
        sleep(2)
        tapEach(["Library", "Search", "Home"], "rail-circle-out")
        leaveByHome()
        app.activate()
        sleep(4)
        tapEach(["Library", "Home"], "rail-after-return")
        mark("grabber")
        if circle.exists, circle.isHittable { circle.tap() } else { mini.tap() }
        let close = app.buttons["nowPlayingClose"]
        XCTAssert(close.waitForExistence(timeout: 6), "now playing didn't open")
        sleep(2)
        close.tap()
        if !close.waitForNonExistence(timeout: 4) {
            // (At its middle the tap did nothing: lower in its touch area, away from the display's top edge.)
            mark("grabber-lower")
            close.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 1.25)).tap()
            XCTAssert(close.waitForNonExistence(timeout: 5), "a tap on the grabber should close now playing")
            XCTFail("the grabber closed only on a tap below its middle")
        }
        syncEnd()
    }

    /// Taps each tab in turn (a tap, never a drag) and checks it is the one selected.
    @MainActor
    private func tapEach(_ labels: [String], _ state: String) {
        for label in labels {
            mark("tap-\(state)-\(label)")
            guard let tab = app.hittableTab(label) else {
                XCTFail("\(state): no \(label) tab in reach")
                continue
            }
            tab.tap()
            Thread.sleep(forTimeInterval: 1.5)
            let selected = app.buttons.matching(NSPredicate(format: "label == %@", label)).allElementsBoundByIndex.contains { $0.isSelected }
            XCTAssert(selected, "\(state): a tap on \(label) didn't switch to it")
        }
    }

    // MARK: Steps

    @MainActor
    private func launchStandIn() throws {
        let env = ProcessInfo.processInfo.environment
        guard env["NAVINX_STANDIN"] != nil else { throw XCTSkip("Not the split's stand-in (TEST_RUNNER_NAVINX_STANDIN)") }
        continueAfterFailure = true
        launch(Self.standIn + more(env))
        XCTAssert(mini.waitForExistence(timeout: 30), "no mini-player (signed in, with a song?)")
        sleep(3)
        let frame = app.windows.firstMatch.frame
        guard frame.width > frame.height else { throw XCTSkip("The stand-in is the cover display turned") }
    }

    @MainActor
    private func launchUpright() throws {
        let env = ProcessInfo.processInfo.environment
        guard env["NAVINX_DUO"] != nil, env["NAVINX_STANDIN"] == nil else { throw XCTSkip("Not the iPhone Duo's cover display (TEST_RUNNER_NAVINX_DUO)") }
        continueAfterFailure = true
        launch(more(env))
        XCTAssert(mini.waitForExistence(timeout: 30), "no mini-player (signed in, with a song?)")
        sleep(3)
    }

    private func more(_ env: [String: String]) -> [String] {
        (env["NAVINX_ARGS"] ?? "").split(separator: " ").map(String.init)
    }

    /// A point on the player's page at the title's height, clear of the hinge's grabber, the cover and the sliders
    /// (where a swipe is theirs).
    @MainActor
    private func onPlayer(_ window: XCUIElement) -> XCUICoordinate {
        let title = app.staticTexts["nowPlayingTitle"]
        return window.coordinate(withNormalizedOffset: CGVector(dx: 0.68, dy: title.frame.midY / max(window.frame.height, 1)))
    }

    /// Opens the player from whatever stands for it now: the circle or the mini-player.
    @MainActor
    private func openSplit(_ step: String) {
        mark("open-\(step)")
        if circle.exists, circle.isHittable { circle.tap() } else if mini.exists { mini.tap() }
        still()
        XCTAssert(bar.waitForExistence(timeout: 8), "\(step): split view didn't open")
        sleep(1)
    }

    /// Two flicks down the page: the mini-player folds into the circle.
    @MainActor
    private func fold(_ window: XCUIElement) {
        mark("fold")
        for _ in 0..<2 {
            window.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.7))
                .press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.3)), withVelocity: .slow, thenHoldForDuration: 0.2)
            sleep(1)
        }
    }

    /// The app's page back at its top: the circle unfolds into the mini-player.
    @MainActor
    private func unfold() {
        guard circle.exists else { return }
        mark("unfold")
        let window = app.windows.firstMatch
        for _ in 0..<3 where circle.exists {
            window.coordinate(withNormalizedOffset: CGVector(dx: 0.22, dy: 0.35))
                .press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.22, dy: 0.9)), withVelocity: .slow, thenHoldForDuration: 0.2)
            sleep(2)
        }
    }

    /// (Until the app is in the background, then long enough for iOS's snapshot passes, which come after.)
    @MainActor
    private func leaveByHome() {
        XCUIDevice.shared.press(.home)
        awaitBackground()
    }

    @MainActor
    private func leaveForAnotherApp() {
        XCUIApplication(bundleIdentifier: "com.apple.Preferences").activate()
        awaitBackground()
    }

    @MainActor
    private func awaitBackground() {
        // (XCUITest's own state of the app can lag: waited for at most 8 s, then the passes' few seconds.)
        let deadline = Date.now.addingTimeInterval(8)
        while app.state == .runningForeground, Date.now < deadline { Thread.sleep(forTimeInterval: 0.3) }
        sleep(4)
    }

    /// True once `predicate` holds for `element`, within `timeout` seconds.
    private func becomes(_ predicate: NSPredicate, _ element: XCUIElement, within timeout: TimeInterval) -> Bool {
        XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: element)], timeout: timeout) == .completed
    }

    @MainActor
    private func syncEnd() {
        mark("end")
        sleep(2)
    }

    /// Nothing is asked of the app for a while after an action (XCUITest's look at it stalls its main thread).
    private func still() {
        Thread.sleep(forTimeInterval: 2.5)
    }

    @MainActor
    private func launch(_ arguments: [String]) {
        if app != nil, app.state != .notRunning { app.terminate() }
        app = XCUIApplication()
        app.launchArguments = arguments + ["-lrclib_fallback", "<false/>"]
        app.launch()
    }

    @MainActor
    private func mark(_ step: String) {
        guard let path = ProcessInfo.processInfo.environment["NAVINX_MARKS"] else { return }
        let line = "\(Date.now.timeIntervalSince1970) \(step)\n"
        if let handle = FileHandle(forWritingAtPath: path) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        } else {
            try? Data(line.utf8).write(to: URL(filePath: path))
        }
    }
}
