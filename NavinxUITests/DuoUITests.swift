import XCTest

/// The iPhone Duo (C17, D78; C30, D122): the mini-player's fold on scroll (a circle above the side rail, or
/// a small capsule in the cover display's landscape), and now playing beside the app on the inner display,
/// open and half open, with the full-screen player when closed (faked there). Live, as the test account
/// `api`; plays nothing itself (the mini-player's song is the one the app keeps, D81). Run it on the Duo with
/// `TEST_RUNNER_NAVINX_DUO=1`; it skips elsewhere. Needs `TEST_RUNNER_NAVINX_LIVE`, and
/// `TEST_RUNNER_NAVINX_SHOTS` for pictures (on the inner display XCUITest's come out black: take them with
/// `simctl io <udid> screenshot --display=3` alongside). Whichever display the simulator's posture puts the
/// app on is tested: the inner display is 951 pt wide, the cover display 466 (or 678 in landscape).
final class DuoUITests: XCTestCase {
    private struct Login: Decodable { let url: String; let username: String; let password: String }

    private var app: XCUIApplication!
    private var shots: URL?
    private var login: Login!

    @MainActor
    func testPlayerBarFolds() throws {
        try start()
        // Scrolling down folds the mini-player into the cover's circle; a tap opens now playing, which closes
        // back into the circle; a long press pops out Previous, Play/Pause and Next (C82). The top of the page
        // brings the mini-player back. (The window's swipe: the app's goes by the device's orientation, which
        // the Duo doesn't change.)
        launch(["-UITestReset"])
        signIn()
        let window = app.windows.firstMatch
        let isInner = window.frame.width >= 800
        XCTAssert(app.buttons["duoPlayerBarCircle"].exists == false, "folded at the top")
        window.swipeUp(velocity: .fast)
        window.swipeUp(velocity: .fast)
        let circle = app.buttons["duoPlayerBarCircle"]
        XCTAssert(circle.waitForExistence(timeout: 5), "two flicks down didn't fold the mini-player")
        shot("1-folded")
        // The capsule runs into the circle (C26, C30), so it's gone once the drop has landed.
        XCTAssert(app.staticTexts["playerBarTitle"].waitForNonExistence(timeout: 3), "the capsule goes while the circle shows")
        // (The circle's place above the rail is checked on pictures: XCUITest reports the inner display's
        // frames in another space, `docs/gotchas.md`.)
        // A tap opens now playing (C82: it no longer unfolds the bar), and closing it lands back in the circle.
        circle.tap()
        let close = app.buttons["nowPlayingClose"]
        XCTAssert(close.waitForExistence(timeout: 5), "the circle didn't open now playing")
        sleep(1)
        shot("2-now-playing")
        close.tap()
        XCTAssert(close.waitForNonExistence(timeout: 5), "the chevron didn't close now playing")
        XCTAssert(circle.waitForExistence(timeout: 5), "closing now playing should leave the circle")
        XCTAssertFalse(app.staticTexts["playerBarTitle"].exists, "closing now playing unfolded the mini-player")
        // A long press pops out the three buttons; one pressed closes them.
        sleep(1)
        circle.press(forDuration: 1)
        let next = app.buttons["duoCircleControlsNext"]
        XCTAssert(next.waitForExistence(timeout: 3), "the long press didn't pop out the buttons")
        XCTAssert(app.buttons["duoCircleControlsPrevious"].exists && app.buttons["duoCircleControlsPlayPause"].exists)
        sleep(1)
        shot("3-buttons")
        next.tap()
        XCTAssert(next.waitForNonExistence(timeout: 3), "a button pressed should close the row")
        XCTAssert(circle.exists, "the row's button shouldn't unfold the mini-player")
        // A touch outside closes them too.
        circle.press(forDuration: 1)
        XCTAssert(next.waitForExistence(timeout: 3))
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.3)).tap()
        XCTAssert(next.waitForNonExistence(timeout: 3), "a tap outside should close the row")
        // The top of the page brings the mini-player back.
        for _ in 0..<8 { window.swipeDown(velocity: .fast) }
        XCTAssert(app.staticTexts["playerBarTitle"].waitForExistence(timeout: 6), "the top of the page didn't bring it back")

        // Landscape on the cover display: it shrinks to the small capsule, and a tap makes it big again.
        guard !isInner else { return }
        launch(["-UITestOrientation", "left"])
        XCTAssert(app.staticTexts["playerBarTitle"].waitForExistence(timeout: 10))
        sleep(3)
        app.windows.firstMatch.swipeUp()
        app.windows.firstMatch.swipeUp()
        let compact = app.descendants(matching: .any)["duoPlayerBarCompact"]
        XCTAssert(compact.waitForExistence(timeout: 5), "landscape didn't shrink the mini-player")
        shot("4-landscape-shrunk")
        // The capsule's middle (the play button is at its end).
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.40, dy: 0.90)).tap()
        XCTAssert(app.buttons["Next"].firstMatch.waitForExistence(timeout: 5), "the tap didn't make it big again")
        shot("5-landscape-big")
        launch(["-UITestOrientation", "portrait"])
    }

    /// The album page's strip (C86, D267): on the cover display upright, scrolling down folds its buttons into
    /// Search as the circle comes, Search still works, and the top of the page spreads them out again. (The
    /// motion is checked on films; `TEST_RUNNER_NAVINX_MARKS` times the steps.)
    @MainActor
    func testStripFoldsIntoSearch() throws {
        try start()
        launch(["-UITestOpenLink", "navinx://album/al2"])
        signInIfAsked()
        let window = app.windows.firstMatch
        guard window.frame.width < 800 else { throw XCTSkip("The strip is the cover display's") }
        let search = app.buttons["Search in album"]
        let more = app.buttons["More options"]
        XCTAssert(search.waitForExistence(timeout: 15), "the album page didn't open")
        XCTAssert(more.waitForExistence(timeout: 5) && more.isHittable, "the strip's group at the top of the page")
        XCTAssert(app.buttons["Add to Favorites"].exists, "the heart at the top of the page")
        mark("fold")
        window.swipeUp(velocity: .fast)
        window.swipeUp(velocity: .fast)
        XCTAssert(app.buttons["duoPlayerBarCircle"].waitForExistence(timeout: 5), "two flicks down didn't fold the mini-player")
        XCTAssert(more.waitForNonExistence(timeout: 3), "the group should fold into Search with the circle")
        XCTAssertFalse(app.buttons["Add to Favorites"].exists)
        XCTAssert(search.exists && search.isHittable, "Search stays")
        sleep(1)
        shot("strip-folded")
        // The one button is still the page's Search.
        search.tap()
        XCTAssert(app.textFields["Filter tracks..."].waitForExistence(timeout: 5), "the folded Search didn't open the filter")
        search.tap()
        XCTAssert(app.textFields["Filter tracks..."].waitForNonExistence(timeout: 5))
        XCTAssertFalse(more.exists, "Search's filter shouldn't spread the group")
        // The top of the page spreads the group out again, with the mini-player.
        mark("unfold")
        for _ in 0..<8 { window.swipeDown(velocity: .fast) }
        XCTAssert(app.staticTexts["playerBarTitle"].waitForExistence(timeout: 6), "the top of the page didn't bring the mini-player back")
        XCTAssert(more.waitForExistence(timeout: 3) && more.isHittable, "the top of the page should spread the group out")
        XCTAssert(app.buttons["Add to Favorites"].exists)
        shot("strip-spread")
    }

    /// Now playing beside the app (C30 bug 17): on the inner display, open or half open, the player takes
    /// the half right of the hinge and the app keeps the other with its tabs and no mini-player, still
    /// usable; closed (the cover display, faked here on the inner one) it's the full-screen player.
    @MainActor
    func testNowPlayingBesideTheApp() throws {
        try start()
        launch([])
        signInIfAsked()
        let window = app.windows.firstMatch.frame
        let isInner = window.width >= 800
        for hinge in ["open", "partial", "closed"] {
            launch(["-UITestHinge", hinge])
            let bar = app.staticTexts["playerBarTitle"]
            XCTAssert(bar.waitForExistence(timeout: 20), "no mini-player (\(hinge))")
            sleep(2)
            bar.tap()
            let close = app.buttons["nowPlayingClose"]
            XCTAssert(close.waitForExistence(timeout: 5), "now playing didn't open (\(hinge))")
            sleep(1)
            if isInner, hinge != "closed" {
                XCTAssertGreaterThanOrEqual(close.frame.minX, window.midX, "now playing should be right of the hinge (\(hinge))")
                XCTAssertFalse(app.staticTexts["playerBarTitle"].exists, "no mini-player beside now playing (\(hinge))")
                // The app is usable beside it: another tab, the player still open.
                let new = app.hittableTab("New")
                XCTAssertNotNil(new, "the tabs should be beside now playing (\(hinge))")
                if let new {
                    XCTAssertLessThan(new.frame.maxX, window.midX, "the tabs should be left of the hinge")
                    new.tap()
                    sleep(1)
                    XCTAssertNotNil(app.hittableTab("Home"), "the tabs should still be there")
                    XCTAssert(close.exists, "a tab beside it shouldn't close now playing")
                    app.hittableTab("Home")?.tap()
                }
            } else {
                XCTAssertLessThan(close.frame.minX, window.midX, "now playing should fill the screen (\(hinge))")
                XCTAssertNil(app.hittableTab("New"), "the full-screen player covers the tabs (\(hinge))")
            }
            close.tap()
            XCTAssert(close.waitForNonExistence(timeout: 5), "the chevron didn't close now playing (\(hinge))")
            XCTAssert(app.staticTexts["playerBarTitle"].waitForExistence(timeout: 5), "the mini-player should be back (\(hinge))")
        }
    }

    /// C83: the Duo folded and unfolded with now playing open (faked: `-UITestHingeThen` changes the posture 3 s
    /// after the player opens, back 4 s later, and again 4 s after that). The player stays open throughout: the
    /// whole window when closed, the half right of the hinge when open, and back. On the inner display only (the
    /// split needs its width).
    @MainActor
    func testPlayerStaysOpenAcrossAFold() throws {
        try start()
        launch([])
        signInIfAsked()
        let window = app.windows.firstMatch.frame
        guard window.width >= 800 else { throw XCTSkip("Needs the inner display (DeviceHub's Open posture)") }
        launch(["-UITestHinge", "closed", "-UITestOpenPlayer", "-UITestHingeThen", "open"])
        let close = app.buttons["nowPlayingClose"]
        XCTAssert(close.waitForExistence(timeout: 30), "now playing didn't open")
        sleep(1)
        XCTAssertLessThan(close.frame.minX, window.midX, "closed: the whole window")
        // Unfolded (3 s after the open): beside the app, still open.
        sleep(4)
        XCTAssert(close.exists, "unfolding closed now playing")
        XCTAssertGreaterThanOrEqual(close.frame.minX, window.midX, "unfolded: the half right of the hinge")
        XCTAssertFalse(app.staticTexts["playerBarTitle"].exists, "no mini-player beside now playing")
        XCTAssertNotNil(app.hittableTab("New"), "the app beside it")
        // Folded again: the whole window, still open.
        sleep(4)
        XCTAssert(close.exists, "folding closed now playing")
        XCTAssertLessThan(close.frame.minX, window.midX, "folded: the whole window again")
        // And unfolded once more.
        sleep(4)
        XCTAssert(close.exists, "the second unfold closed now playing")
        XCTAssertGreaterThanOrEqual(close.frame.minX, window.midX)
        close.tap()
        XCTAssert(close.waitForNonExistence(timeout: 5), "the chevron didn't close now playing")
        XCTAssert(app.staticTexts["playerBarTitle"].waitForExistence(timeout: 5), "the mini-player should be back")
    }

    /// C83: beside the player, a page scrolled down shrinks the tab bar a little; scrolled back up it's restored.
    /// (The tab buttons' frames follow the bar's drawing; pictures: `simctl io … --display=3` alongside.)
    @MainActor
    func testTabBarShrinksBesideThePlayer() throws {
        try start()
        launch([])
        signInIfAsked()
        let window = app.windows.firstMatch.frame
        guard window.width >= 800 else { throw XCTSkip("Needs the inner display (DeviceHub's Open posture)") }
        launch(["-UITestHinge", "open", "-UITestOpenPlayer"])
        let close = app.buttons["nowPlayingClose"]
        XCTAssert(close.waitForExistence(timeout: 30), "now playing didn't open")
        sleep(2)
        guard let tab = app.hittableTab("New") else { return XCTFail("no tabs beside the player") }
        let rest = tab.frame
        mark("rest")
        // The page's own scroll view, left of the hinge (one of them is the player's), found afresh each time.
        // XCUITest's swipes on the inner display don't always land (`docs/gotchas.md`): up to three tries.
        func page() -> XCUIElement? {
            app.scrollViews.allElementsBoundByIndex.first {
                $0.frame.maxX <= window.midX + 1 && $0.frame.height > window.height / 2 && $0.isHittable
            }
        }
        func barHeight() -> CGFloat { app.hittableTab("New")?.frame.height ?? 0 }
        for _ in 0..<3 where barHeight() > rest.height - 2 {
            page()?.swipeUp(velocity: .slow)
            sleep(2)
        }
        mark("shrunk")
        let shrunk = app.hittableTab("New")?.frame ?? .zero
        XCTAssertLessThan(shrunk.height, rest.height - 2, "scrolling down should shrink the bar")
        XCTAssertGreaterThanOrEqual(shrunk.maxY, rest.maxY - 2, "the bar shrinks toward its foot")
        for _ in 0..<3 where barHeight() < rest.height - 1 {
            page()?.swipeDown(velocity: .slow)
            sleep(2)
        }
        mark("restored")
        XCTAssertEqual(barHeight(), rest.height, accuracy: 1, "scrolling up should restore the bar")
        XCTAssert(close.exists, "scrolling beside the player shouldn't close it")
        close.tap()
        XCTAssert(close.waitForNonExistence(timeout: 5))
    }

    /// C84: the artist's name asks where to go (any display); on the inner display the full-screen bar puts the
    /// player over the whole display, the Queue toggle opens the queue right of the hinge and closes it again, and
    /// the bar takes the player back to its half.
    @MainActor
    func testArtistMenuAndFullScreenBar() throws {
        try start()
        launch(["-UITestOpenPlayer", "-UITestOrientation", "portrait"])
        signInIfAsked()
        let close = app.buttons["nowPlayingClose"]
        if !close.waitForExistence(timeout: 20) {
            launch(["-UITestOpenPlayer", "-UITestOrientation", "portrait"])
            XCTAssert(close.waitForExistence(timeout: 20), "now playing didn't open")
        }
        sleep(2)
        let artist = app.buttons["nowPlayingArtist"]
        XCTAssert(artist.waitForExistence(timeout: 5), "no artist name")
        artist.tap()
        let album = app.buttons["Go to Album"]
        XCTAssert(album.waitForExistence(timeout: 5), "the artist's menu has no Go to Album")
        XCTAssert(app.buttons["Go to Artist"].exists || app.buttons["Field Radio"].exists, "the artist's menu has no artist")
        sleep(1)
        shot("c84-artist-menu")
        album.tap()
        XCTAssert(close.waitForNonExistence(timeout: 5), "Go to Album should close the player")

        let window = app.windows.firstMatch.frame
        guard window.width >= 800 else { throw XCTSkip("The full-screen bar needs the inner display (DeviceHub's Open posture)") }
        launch(["-UITestOpenPlayer"])
        XCTAssert(close.waitForExistence(timeout: 20), "now playing didn't open")
        sleep(2)
        XCTAssertGreaterThanOrEqual(close.frame.minX, window.midX, "the player should start beside the app")
        let bar = app.otherElements["nowPlayingFullScreenBar"]
        XCTAssert(bar.waitForExistence(timeout: 5), "no full-screen bar")
        mark("full")
        bar.tap()
        sleep(2)
        XCTAssertLessThan(close.frame.minX, window.midX, "the bar should put the player over the whole display")
        XCTAssertNil(app.hittableTab("New"), "the app is behind the full-screen player")
        mark("queue")
        app.buttons["nowPlayingQueue"].tap()
        sleep(2)
        let aside = app.descendants(matching: .any)["nowPlayingAside"]
        XCTAssert(aside.waitForExistence(timeout: 5), "the queue didn't open beside the player")
        XCTAssertGreaterThanOrEqual(aside.frame.minX, window.midX - 2, "the queue should be right of the hinge")
        XCTAssertLessThan(app.otherElements["nowPlayingCover"].frame.maxX, window.midX + 2, "the player should be left of the hinge")
        mark("queue closed")
        app.buttons["nowPlayingQueue"].tap()
        XCTAssert(aside.waitForNonExistence(timeout: 5), "the Queue toggle should close the aside")
        mark("half")
        bar.tap()
        sleep(2)
        XCTAssertGreaterThanOrEqual(close.frame.minX, window.midX, "the bar should take the player back to its half")
        XCTAssertNotNil(app.hittableTab("New"), "the app is back beside the player")
        close.tap()
        XCTAssert(close.waitForNonExistence(timeout: 5), "the chevron didn't close now playing")
    }

    /// Builders C's and A's C30 work on the Duo's rail: Settings hides the rail and the folded circle, and both
    /// come back on leaving (bugs 3 and 4, D124). (The Library's search, bug 8, left with D210.)
    /// On the inner display with the player closed the rail and the strip are as on the cover display.
    @MainActor
    func testSettingsBesideTheRail() throws {
        try start()
        launch([])
        signInIfAsked()
        let window = app.windows.firstMatch
        XCTAssert(app.staticTexts["playerBarTitle"].waitForExistence(timeout: 20), "no mini-player")
        XCTAssert(app.selectTab("Home"))
        sleep(1)
        window.swipeUp(velocity: .fast)
        window.swipeUp(velocity: .fast)
        let circle = app.buttons["duoPlayerBarCircle"]
        XCTAssert(circle.waitForExistence(timeout: 5), "two flicks down didn't fold the mini-player")
        app.buttons["settingsGear"].firstMatch.tap()
        XCTAssert(app.buttons["settingsTab-Server"].waitForExistence(timeout: 8), "Settings didn't open")
        sleep(2)
        XCTAssertFalse(circle.exists && circle.isHittable, "Settings: the folded circle should be covered")
        XCTAssertNil(app.hittableTab("New"), "Settings: the rail should be covered")
        app.buttons["BackButton"].firstMatch.tap()
        // Back on Home the mini-player shows again: the circle, or the full capsule (Settings arriving at its
        // top unfolds it, as a push does on a phone: the open item of `ChromeUITests/testBarAcrossPushAndPop`).
        let bar = app.staticTexts["playerBarTitle"]
        XCTAssert(circle.waitForExistence(timeout: 5) || bar.exists, "back on Home: the mini-player should be back")
        XCTAssertNotNil(app.hittableTab("New"), "back on Home: the rail should be back")
        // (C82: a tap on the circle opens now playing; the top of the page brings the mini-player back.)
        if circle.exists { for _ in 0..<8 { window.swipeDown(velocity: .fast) } }
        XCTAssert(bar.waitForExistence(timeout: 5))
    }

    @MainActor
    private func start() throws {
        continueAfterFailure = true
        let env = ProcessInfo.processInfo.environment
        guard env["NAVINX_DUO"] != nil else { throw XCTSkip("Not the iPhone Duo (TEST_RUNNER_NAVINX_DUO)") }
        guard let path = env["NAVINX_LIVE"] else { throw XCTSkip("No login file (TEST_RUNNER_NAVINX_LIVE)") }
        login = try JSONDecoder().decode(Login.self, from: Data(contentsOf: URL(filePath: path)))
        if let dir = env["NAVINX_SHOTS"] {
            shots = URL(filePath: dir)
            try? FileManager.default.createDirectory(at: shots!, withIntermediateDirectories: true)
        }
    }

    @MainActor
    private func launch(_ arguments: [String]) {
        if app != nil, app.state != .notRunning { app.terminate() }
        app = XCUIApplication()
        app.launchArguments = arguments
        app.launch()
    }

    /// Signs in if the app is at the login screen (a simulator another run left signed out).
    @MainActor
    private func signInIfAsked() {
        if app.buttons["connect"].waitForExistence(timeout: 5) { signIn() }
    }

    @MainActor
    private func signIn() {
        XCTAssert(app.buttons["connect"].waitForExistence(timeout: 10))
        for (field, text) in [
            (app.textFields["Server URL"], login.url),
            (app.textFields["Username"], login.username),
            (app.secureTextFields["Password"], login.password + "\n"),
        ] {
            XCTAssert(field.waitForExistence(timeout: 5))
            field.tap()
            field.typeText(text)
        }
        let notNow = app.buttons["Not Now"]
        if notNow.waitForExistence(timeout: 12) { notNow.tap() }
        XCTAssert(app.staticTexts["Liked Songs"].waitForExistence(timeout: 20))
        sleep(4)
        if notNow.exists { notNow.tap() }
    }

    /// Writes the time of a step to `TEST_RUNNER_NAVINX_MARKS` (for a film taken alongside).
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

    @MainActor
    private func shot(_ name: String) {
        guard let shots else { return }
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: shots.appending(path: "duo-\(name).png"))
    }
}
