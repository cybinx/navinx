import XCTest

/// C103: walks for films of the Duo's motion, one screen at a time. Nothing is asserted about the motion itself
/// (the films and the per-frame logs are the check); each step's time goes to `TEST_RUNNER_NAVINX_MARKS`, so a film
/// taken alongside can be cut at it. Signed in already (a made-up local server is enough; the album, artist and
/// playlist are its `al2`, `ar0` and `pl1`).
///
/// - `testCoverWalk` (`TEST_RUNNER_NAVINX_DUO=1`, the cover display upright; `TEST_RUNNER_NAVINX_WALK` =
///   `home`, `new`, `library`, `search`, `album`, `artist` or `playlist`): the circle's fold by two flicks, its long
///   press, the player opened out of it and closed back by a pull down and by the grabber, the unfold at the top
///   of the page, the player out of the mini-player and back, and a slow fold under the finger.
/// - `testSplitWalk` (`TEST_RUNNER_NAVINX_STANDIN=1`, the cover display turned and made to split,
///   `-UITestSplitOnCover`; `TEST_RUNNER_NAVINX_INNER_TRAITS=1` gives it the inner display's size classes,
///   `TEST_RUNNER_NAVINX_TOP_INSET` a status bar's band): split view opened by a tap, closed by a pull down, a swipe right (fast and slow) and
///   from the grabber, a short drag taken back, the left half scrolled (the tabs shrink), a tab switched, full
///   screen with the queue and the lyrics, a close from full screen, and a close with the tabs shrunk.
/// - `testSettingsWalk` (`TEST_RUNNER_NAVINX_DUO=1`): Settings' column, each tab tapped in turn.
final class DuoWalkUITests: XCTestCase {
    private struct Login: Decodable { let url: String; let username: String; let password: String }

    private var app: XCUIApplication!

    /// Run first on a throwaway simulator: signs out whatever was there (`-UITestReset`, so never on a simulator
    /// whose sign-in matters) and signs in with the login file in `TEST_RUNNER_NAVINX_LIVE`, then waits for the
    /// mini-player's song. The walks below start from that sign-in.
    @MainActor
    func testSignIn() throws {
        let env = ProcessInfo.processInfo.environment
        guard env["NAVINX_DUO"] != nil, let path = env["NAVINX_LIVE"] else {
            throw XCTSkip("Needs TEST_RUNNER_NAVINX_DUO and a login file in TEST_RUNNER_NAVINX_LIVE")
        }
        let login = try JSONDecoder().decode(Login.self, from: Data(contentsOf: URL(filePath: path)))
        launch(["-UITestReset"])
        XCTAssert(app.buttons["connect"].waitForExistence(timeout: 15), "no sign-in screen")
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
        let later = app.buttons.matching(NSPredicate(format: "label == 'Not now'")).firstMatch
        if later.waitForExistence(timeout: 5) { later.tap() }
        if !app.staticTexts["playerBarTitle"].waitForExistence(timeout: 15) {
            // No song kept yet: one is started from the made-up album, and paused.
            launch(["-UITestOpenLink", "navinx://album/al2"])
            let song = app.staticTexts["Invented Song 1"].firstMatch
            XCTAssert(song.waitForExistence(timeout: 20), "the album page didn't open")
            song.tap()
            XCTAssert(app.staticTexts["playerBarTitle"].waitForExistence(timeout: 20), "no mini-player after a song was tapped")
            let pause = app.buttons["playerBarPlayPause"]
            if pause.waitForExistence(timeout: 3) { pause.tap() }
        }
        sleep(2)
    }

    @MainActor
    func testCoverWalk() throws {
        let env = ProcessInfo.processInfo.environment
        guard env["NAVINX_DUO"] != nil else { throw XCTSkip("Not the iPhone Duo (TEST_RUNNER_NAVINX_DUO)") }
        continueAfterFailure = true
        let screen = env["NAVINX_WALK"] ?? "home"
        var arguments = ["-UITestProbeNow", "-UITestDumpTabs"]
        switch screen {
        case "album": arguments += ["-UITestOpenLink", "navinx://album/al2"]
        case "artist": arguments += ["-UITestOpenLink", "navinx://artist/ar0"]
        case "playlist": arguments += ["-UITestOpenLink", "navinx://playlist/pl1"]
        default: break
        }
        launch(arguments)
        let mini = app.staticTexts["playerBarTitle"]
        XCTAssert(mini.waitForExistence(timeout: 30), "no mini-player (signed in, with a song?)")
        sleep(2)
        let window = app.windows.firstMatch
        guard window.frame.width < 600 else { throw XCTSkip("The circle is the cover display's, upright") }
        switch screen {
        case "new": XCTAssert(app.selectTab("New"))
        case "library": XCTAssert(app.selectTab("Library"))
        case "search":
            XCTAssert(app.selectTab("Search"))
            let field = app.searchFields.firstMatch
            if field.waitForExistence(timeout: 5) {
                field.tap()
                field.typeText("in\n")
            }
        default: break
        }
        sleep(3)
        let circle = app.buttons["duoPlayerBarCircle"]
        let close = app.buttons["nowPlayingClose"]

        mark("fold")
        window.swipeUp(velocity: .fast)
        window.swipeUp(velocity: .fast)
        still()
        let folded = circle.waitForExistence(timeout: 5)
        if folded {
            mark("press")
            circle.press(forDuration: 0.6)
            still()
            let next = app.buttons["duoCircleControlsNext"]
            XCTAssert(next.waitForExistence(timeout: 3), "the long press didn't open the controls")
            sleep(2)
            mark("controls-close")
            // A tap on the open row's art (its leading end) closes them.
            circle.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.5)).tap()
            still()
            _ = next.waitForNonExistence(timeout: 3)
            sleep(2)

            mark("open-circle")
            circle.tap()
            still()
            XCTAssert(close.waitForExistence(timeout: 6), "a tap on the circle should open now playing")
            sleep(3)
            mark("close-pull")
            pullDown(by: 420)
            still()
            XCTAssert(close.waitForNonExistence(timeout: 6), "a pull down should close now playing")
            sleep(3)

            if circle.exists {
                mark("open-circle-2")
                circle.tap()
                still()
                _ = close.waitForExistence(timeout: 6)
                sleep(3)
                mark("close-tap")
                if close.isHittable { close.tap() } else { pullDown(by: 420) }
                still()
                _ = close.waitForNonExistence(timeout: 6)
                sleep(3)
            }

            mark("unfold")
            for _ in 0..<6 where !(mini.exists && mini.isHittable) {
                window.swipeDown(velocity: .fast)
                still()
            }
            XCTAssert(mini.waitForExistence(timeout: 6), "the top of the page should bring the mini-player back")
        }

        mark("open-mini")
        mini.tap()
        still()
        XCTAssert(close.waitForExistence(timeout: 6), "a tap on the mini-player should open now playing")
        sleep(3)
        mark("close-mini")
        pullDown(by: 420)
        still()
        XCTAssert(close.waitForNonExistence(timeout: 6))
        sleep(3)

        if folded {
            // The fold under a slow finger, then the way back to the top under it.
            mark("slow-fold")
            window.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.7))
                .press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.35)),
                       withVelocity: .slow, thenHoldForDuration: 1.5)
            sleep(2)
            mark("slow-back")
            for _ in 0..<3 {
                window.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.35))
                    .press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.85)),
                           withVelocity: .slow, thenHoldForDuration: 0.5)
            }
            sleep(3)
        }
        syncEnd()
    }

    @MainActor
    func testSplitWalk() throws {
        let env = ProcessInfo.processInfo.environment
        guard env["NAVINX_STANDIN"] != nil else { throw XCTSkip("Not the split's stand-in (TEST_RUNNER_NAVINX_STANDIN)") }
        continueAfterFailure = true
        var arguments = ["-UITestHinge", "open", "-UITestOrientation", "left", "-UITestSplitOnCover",
                         "-UITestProbeNow", "-UITestDumpTabs", "-UITestDumpTitles"]
        if let inset = env["NAVINX_TOP_INSET"] { arguments += ["-UITestTopInset", inset] }
        // The inner display isn't vertically compact (951 x 669 pt): with its traits the stand-in folds into the
        // circle above the rail, as there, rather than landscape's small capsule.
        if env["NAVINX_INNER_TRAITS"] != nil { arguments += ["-UITestInnerTraits"] }
        launch(arguments)
        let mini = app.staticTexts["playerBarTitle"]
        XCTAssert(mini.waitForExistence(timeout: 30), "no mini-player (signed in, with a song?)")
        sleep(3)
        let window = app.windows.firstMatch
        let frame = window.frame
        guard frame.width > frame.height else { throw XCTSkip("The stand-in is the cover display turned") }
        let bar = app.descendants(matching: .any)["nowPlayingFullScreenBar"]
        let title = app.staticTexts["nowPlayingTitle"]
        let circle = app.buttons["duoPlayerBarCircle"]

        /// Opens the player from whatever stands for it now: the circle or the mini-player.
        func open(_ step: String) {
            mark(step)
            if circle.exists, circle.isHittable { circle.tap() } else if mini.exists { mini.tap() }
            still()
            // (Landscape's small capsule unfolds at a tap: the mini-player it gives back opens at the next.)
            if !bar.waitForExistence(timeout: 2), mini.exists, mini.isHittable {
                mini.tap()
                still()
            }
            XCTAssert(bar.waitForExistence(timeout: 8), "\(step): split view didn't open")
            sleep(1)
        }
        func closed(_ step: String) {
            still()
            XCTAssert(bar.waitForNonExistence(timeout: 8), "\(step): split view didn't close")
            sleep(1)
        }
        /// A drag in the app's half, by shares of the window's height.
        func scrollHalf(from: CGFloat, to: CGFloat) {
            // (Slowly: a quick drag that starts on a cover in the page was taken for a press on it, and scrolled nothing.)
            window.coordinate(withNormalizedOffset: CGVector(dx: 0.22, dy: from))
                .press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.22, dy: to)),
                       withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        /// A point on the player's page at the title's height, clear of the hinge's grabber (the title's own frame
        /// reaches left of the hinge, into the app's half, where a swipe is the app's).
        func onPlayer() -> XCUICoordinate {
            window.coordinate(withNormalizedOffset: CGVector(dx: 0.68, dy: title.frame.midY / frame.height))
        }
        func swipeRight(slow: Bool) {
            let start = onPlayer()
            let reach = frame.width * (slow ? 0.19 : 0.26)
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: reach, dy: 0)),
                        withVelocity: slow ? .slow : .fast, thenHoldForDuration: slow ? 0.4 : 0)
        }

        open("open-tap")
        mark("close-pull")
        let grip = onPlayer()
        grip.press(forDuration: 0.05, thenDragTo: grip.withOffset(CGVector(dx: 0, dy: 260)), withVelocity: .fast, thenHoldForDuration: 0)
        closed("close-pull")

        open("open-2")
        mark("swipe-right-fast")
        swipeRight(slow: false)
        closed("swipe-right-fast")

        open("open-3")
        guard bar.exists else { return syncEnd() }
        mark("grabber-short")
        let handle = bar.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5))
        handle.press(forDuration: 0.05, thenDragTo: handle.withOffset(CGVector(dx: 40, dy: 0)), withVelocity: .slow, thenHoldForDuration: 0.3)
        still()
        XCTAssert(bar.exists, "a short drag right on the grabber should spring back")

        mark("scroll-half")
        scrollHalf(from: 0.75, to: 0.3)
        sleep(1)
        scrollHalf(from: 0.75, to: 0.3)
        sleep(2)
        mark("scroll-top")
        for _ in 0..<4 { scrollHalf(from: 0.35, to: 0.9) }
        sleep(2)

        mark("tab-library")
        app.hittableTab("Library")?.tap()
        sleep(2)
        mark("tab-home")
        app.hittableTab("Home")?.tap()
        sleep(2)

        mark("full-on")
        bar.tap()
        sleep(3)
        for (step, name) in [("queue", "nowPlayingQueue"), ("lyrics", "nowPlayingLyrics"), ("aside-off", "nowPlayingLyrics")] {
            mark(step)
            app.buttons.matching(identifier: name).allElementsBoundByIndex.first { $0.isHittable }?.tap()
            sleep(2)
        }
        mark("full-off")
        bar.tap()
        sleep(3)

        mark("full-on-2")
        bar.tap()
        sleep(3)
        mark("close-from-full")
        let close = app.buttons.matching(identifier: "nowPlayingClose").allElementsBoundByIndex.first { $0.isHittable }
        if let close {
            close.tap()
            closed("close-from-full")
        } else {
            // No close in reach in full screen: back to the half.
            bar.tap()
            sleep(3)
        }

        if !bar.exists { open("open-4") }
        mark("shrink")
        scrollHalf(from: 0.75, to: 0.3)
        sleep(1)
        scrollHalf(from: 0.75, to: 0.3)
        sleep(2)
        mark("close-shrunk")
        swipeRight(slow: false)
        closed("close-shrunk")

        open("open-5")
        mark("swipe-right-slow")
        swipeRight(slow: true)
        closed("swipe-right-slow")

        open("open-6")
        mark("grabber-down")
        handle.press(forDuration: 0.05, thenDragTo: handle.withOffset(CGVector(dx: 0, dy: 220)), withVelocity: .fast, thenHoldForDuration: 0)
        closed("grabber-down")

        open("open-7")
        mark("grabber-right")
        handle.press(forDuration: 0.05, thenDragTo: handle.withOffset(CGVector(dx: (frame.maxX - bar.frame.minX) * 0.7, dy: 0)),
                     withVelocity: .fast, thenHoldForDuration: 0)
        closed("grabber-right")
        syncEnd()
    }

    /// C103: beside the player, a finger on the app's half is the app's: a drag down there scrolls its page back
    /// up and a drag right on a sideways row scrolls the row; neither moves the player. (Filmed for C103: a drag
    /// down on the app's half pulled the player down and closed it.)
    @MainActor
    func testAppHalfDragsLeaveThePlayerAlone() throws {
        let env = ProcessInfo.processInfo.environment
        guard env["NAVINX_STANDIN"] != nil else { throw XCTSkip("Not the split's stand-in (TEST_RUNNER_NAVINX_STANDIN)") }
        continueAfterFailure = true
        var arguments = ["-UITestHinge", "open", "-UITestOrientation", "left", "-UITestSplitOnCover", "-UITestOpenPlayer"]
        if env["NAVINX_INNER_TRAITS"] != nil { arguments += ["-UITestInnerTraits"] }
        launch(arguments)
        let bar = app.descendants(matching: .any)["nowPlayingFullScreenBar"]
        XCTAssert(bar.waitForExistence(timeout: 30), "split view didn't open")
        sleep(3)
        let window = app.windows.firstMatch
        let title = app.staticTexts["nowPlayingTitle"]
        let rest = title.frame
        func drag(_ from: CGVector, _ to: CGVector, hold: TimeInterval) {
            window.coordinate(withNormalizedOffset: from)
                .press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: to), withVelocity: .slow, thenHoldForDuration: hold)
        }
        // The page scrolled down a little first, so a drag down has somewhere to scroll back to.
        mark("up")
        drag(CGVector(dx: 0.22, dy: 0.7), CGVector(dx: 0.22, dy: 0.35), hold: 0.2)
        still()
        mark("down-held")
        drag(CGVector(dx: 0.22, dy: 0.35), CGVector(dx: 0.22, dy: 0.8), hold: 1.5)
        still()
        XCTAssert(bar.exists, "a drag down on the app's half shouldn't close the player")
        XCTAssertEqual(title.frame.minY, rest.minY, accuracy: 2, "nor leave it moved")
        mark("right-held")
        drag(CGVector(dx: 0.08, dy: 0.5), CGVector(dx: 0.4, dy: 0.5), hold: 1.5)
        still()
        XCTAssert(bar.exists, "a drag right on the app's half shouldn't close the player")
        XCTAssertEqual(title.frame.minX, rest.minX, accuracy: 2, "nor leave it moved")
        syncEnd()
    }

    /// C103: a close while the page's scroll has the tab bar small (0.70): the bar grows back along the close's way
    /// (it was put back to its full size on the close's first frame). For a film; the close itself is asserted.
    @MainActor
    func testCloseWithTheBarShrunk() throws {
        let env = ProcessInfo.processInfo.environment
        guard env["NAVINX_STANDIN"] != nil else { throw XCTSkip("Not the split's stand-in (TEST_RUNNER_NAVINX_STANDIN)") }
        continueAfterFailure = true
        var arguments = ["-UITestHinge", "open", "-UITestOrientation", "left", "-UITestSplitOnCover", "-UITestProbeNow", "-UITestDumpTabs"]
        if env["NAVINX_INNER_TRAITS"] != nil { arguments += ["-UITestInnerTraits"] }
        launch(arguments)
        // (Opened by hand once the turned display has settled: opened by a launch argument, the open can come before
        // the rail is laid out, and its close then has no rail to go back to.)
        let mini = app.staticTexts["playerBarTitle"]
        XCTAssert(mini.waitForExistence(timeout: 30), "no mini-player (signed in, with a song?)")
        sleep(3)
        mini.tap()
        still()
        let bar = app.descendants(matching: .any)["nowPlayingFullScreenBar"]
        XCTAssert(bar.waitForExistence(timeout: 10), "split view didn't open")
        let window = app.windows.firstMatch
        let frame = window.frame
        guard let tab = app.hittableTab("New") else { return XCTFail("no tabs beside the player") }
        let whole = tab.frame.height
        mark("shrink")
        // (Up to three tries, from a heading rather than a cover: a drag that starts on a cover can be taken for a
        // press on it, as `DuoTabsUITests` found.)
        for _ in 0..<3 where (app.hittableTab("New")?.frame.height ?? 0) > whole * 0.9 {
            window.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.52))
                .press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.2)), withVelocity: .slow, thenHoldForDuration: 0.2)
            still()
        }
        XCTAssertEqual((app.hittableTab("New")?.frame.height ?? 0) / whole, 0.70, accuracy: 0.05, "scrolled down, the bar is small")
        mark("close-shrunk")
        let start = window.coordinate(withNormalizedOffset: CGVector(dx: 0.68, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: frame.width * 0.19, dy: 0)), withVelocity: .slow, thenHoldForDuration: 0.4)
        still()
        XCTAssert(bar.waitForNonExistence(timeout: 8), "the swipe should close split view")
        syncEnd()
    }

    @MainActor
    func testSettingsWalk() throws {
        let env = ProcessInfo.processInfo.environment
        guard env["NAVINX_DUO"] != nil else { throw XCTSkip("Not the iPhone Duo (TEST_RUNNER_NAVINX_DUO)") }
        continueAfterFailure = true
        var arguments = ["-UITestOpenSettings", "-UITestAdmin", "YES"]
        if env["NAVINX_STANDIN"] != nil { arguments += ["-UITestOrientation", "left"] }
        launch(arguments)
        let first = app.buttons["settingsTab-Playback"]
        XCTAssert(first.waitForExistence(timeout: 30), "Settings didn't open")
        sleep(3)
        for name in ["Storage", "Server", "Display", "About", "Admin", "Display", "Playback"] {
            mark("tab-\(name)")
            let tab = app.buttons["settingsTab-\(name)"]
            if tab.waitForExistence(timeout: 3), tab.isHittable { tab.tap() }
            // (Long enough on Appearance for its name to slide out and back.)
            sleep(name == "Display" ? 7 : 2)
        }
        syncEnd()
    }

    /// The walk's end, with a moment a film can be lined up on: the Home button's press takes the app off the
    /// display at the time written as `sync-home`.
    @MainActor
    private func syncEnd() {
        mark("end")
        sleep(2)
        mark("sync-home")
        XCUIDevice.shared.press(.home)
        sleep(3)
    }

    /// Nothing is asked of the app for a while after an action: XCUITest's look at it holds its main thread, and a
    /// film of the motion then shows a stall that isn't the app's (filmed: 0.3 s with no frame, a third of a second
    /// into an open, as the test waited for the close button).
    private func still() {
        Thread.sleep(forTimeInterval: 2.5)
    }

    /// A pull down on now playing, from its title.
    @MainActor
    private func pullDown(by distance: CGFloat) {
        let title = app.staticTexts["nowPlayingTitle"]
        guard title.waitForExistence(timeout: 3) else { return }
        let start = title.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: distance)), withVelocity: .fast, thenHoldForDuration: 0)
    }

    @MainActor
    private func launch(_ arguments: [String]) {
        if app != nil, app.state != .notRunning { app.terminate() }
        app = XCUIApplication()
        // (The lyrics look-up's question already answered No, so no alert covers a film.)
        app.launchArguments = arguments + ["-lrclib_fallback", "<false/>"]
        app.launch()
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
}
