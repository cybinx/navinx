import XCTest

/// Now playing beside the app on the Duo's inner display (C89): the swipe to the right that closes it, the
/// full-screen panel's switch between the queue and the lyrics, and an unfold with the player open, which shows it
/// already open in its half. Runs wherever the split applies: the Duo's inner display (DeviceHub's Open posture), or
/// a turned iPhone 17 Pro Max as its stand-in (`-UITestHinge open -UITestOrientation left`, 956 pt wide; the C84
/// gotcha), and skips elsewhere. Needs a login file in `TEST_RUNNER_NAVINX_LIVE` (a made-up local server is
/// enough: nothing is written). The LRCLIB question is answered No by a launch argument, so no alert stops it.
final class DuoPlayerUITests: XCTestCase {
    private struct Login: Decodable { let url: String; let username: String; let password: String }

    private var app: XCUIApplication!
    private var login: Login!

    /// A swipe to the right on the player's page closes it into the app, which takes its whole width back.
    @MainActor
    func testSwipeRightClosesThePlayerBesideTheApp() throws {
        try start()
        let window = try openBesideTheApp()
        let close = app.buttons["nowPlayingClose"]
        // From the title, clear of the cover's fling and the sliders, most of the half to the right.
        let title = app.staticTexts["nowPlayingTitle"]
        XCTAssert(title.waitForExistence(timeout: 5), "no title")
        let start = title.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5))
        let end = start.withOffset(CGVector(dx: (window.maxX - title.frame.minX) * 0.7, dy: 0))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0)
        XCTAssert(close.waitForNonExistence(timeout: 5), "a swipe to the right should close the player beside the app")
        XCTAssert(app.staticTexts["playerBarTitle"].waitForExistence(timeout: 5), "the mini-player should be back")
        XCTAssertGreaterThan(app.hittableTab("Home")?.frame.maxX ?? 0, 0, "the tabs should be back")
    }

    /// C97: a drag right that starts on the full-screen bar's grabber (at the hinge) closes the player as the swipe
    /// right does, following the finger; a short one let go springs back. Runs on the Duo's cover display turned too
    /// (`-UITestSplitOnCover`), which has the Duo's own rail and strip.
    @MainActor
    func testSwipeRightFromTheGrabberClosesThePlayer() throws {
        try start()
        let window = try openBesideTheApp(extra: ["-UITestSplitOnCover"])
        let close = app.buttons["nowPlayingClose"]
        let bar = app.descendants(matching: .any)["nowPlayingFullScreenBar"]
        XCTAssert(bar.waitForExistence(timeout: 5), "no full-screen bar")
        let start = bar.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5))
        // Short and slow: it follows the finger, then springs back into its half.
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 40, dy: 0)), withVelocity: .slow, thenHoldForDuration: 0.3)
        sleep(1)
        XCTAssert(close.exists, "a short drag right on the grabber should spring back")
        XCTAssertGreaterThanOrEqual(close.frame.minX, window.midX - 2, "back in its half")
        // Most of the half: it closes.
        let reach = (window.maxX - bar.frame.minX) * 0.7
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: reach, dy: 0)), withVelocity: .fast, thenHoldForDuration: 0)
        XCTAssert(close.waitForNonExistence(timeout: 5), "a drag right from the grabber should close the player")
        XCTAssert(app.staticTexts["playerBarTitle"].waitForExistence(timeout: 5) || app.descendants(matching: .any)["duoPlayerBarCircle"].exists,
                  "the mini-player or the circle should be back")
    }

    /// In full screen the Queue and Lyrics toggles open the panel right of the hinge, swap it, and close it.
    @MainActor
    func testAsideSwitchesBetweenTheQueueAndTheLyrics() throws {
        try start()
        let window = try openBesideTheApp()
        let bar = app.descendants(matching: .any)["nowPlayingFullScreenBar"]
        XCTAssert(bar.waitForExistence(timeout: 5), "no full-screen bar")
        bar.tap()
        sleep(2)
        let close = app.buttons["nowPlayingClose"]
        XCTAssertLessThan(close.frame.minX, window.midX, "the bar should put the player over the whole display")
        let aside = app.descendants(matching: .any)["nowPlayingAside"]
        XCTAssertFalse(aside.exists, "no aside before a toggle")
        tapShown("nowPlayingQueue")
        XCTAssert(aside.waitForExistence(timeout: 5), "the queue didn't open beside the player")
        sleep(1)
        XCTAssertGreaterThanOrEqual(aside.frame.minX, window.midX - 2, "the aside should be right of the hinge")
        // (The swipe pages' own queue and lyrics stay in the scroll view, off the display.)
        func queueInAside() -> Bool {
            app.staticTexts.matching(identifier: "Up Next").allElementsBoundByIndex.contains {
                $0.frame.minX >= window.midX - 2 && $0.frame.maxX <= window.maxX + 2
            }
        }
        XCTAssert(queueInAside(), "the aside should show the queue")
        tapShown("nowPlayingLyrics")
        sleep(1)
        XCTAssert(aside.exists, "the switch should keep the aside open")
        let lyrics = app.descendants(matching: .any).matching(NSPredicate(format: "identifier IN %@", ["lyricsList", "noLyrics", "lyricsLoading"]))
        XCTAssertGreaterThan(lyrics.count, 0, "the aside should show the lyrics")
        XCTAssertFalse(queueInAside(), "the queue should have left the aside")
        XCTAssertGreaterThanOrEqual(aside.frame.minX, window.midX - 2, "the aside stays right of the hinge")
        tapShown("nowPlayingLyrics")
        XCTAssert(aside.waitForNonExistence(timeout: 5), "the Lyrics toggle should close the aside")
        bar.tap()
        sleep(2)
        XCTAssertGreaterThanOrEqual(close.frame.minX, window.midX, "the bar should take the player back to its half")
    }

    /// Unfolded with the player open (faked: `-UITestHingeThen open` 3 s after the open), it's in its half at once,
    /// with no slide in: every look at it from the moment it's right of the hinge finds it in the same place.
    @MainActor
    func testUnfoldWithThePlayerOpenShowsItAlreadyOpen() throws {
        try start()
        _ = try openBesideTheApp()
        launch(["-UITestHinge", "closed", "-UITestOpenPlayer", "-UITestHingeThen", "open"])
        let window = app.windows.firstMatch.frame
        let close = app.buttons["nowPlayingClose"]
        XCTAssert(close.waitForExistence(timeout: 30), "now playing didn't open")
        XCTAssertLessThan(close.frame.minX, window.midX, "folded: the whole window")
        // Watch for the unfold, then for a second after it.
        var places: [CGFloat] = []
        let deadline = Date.now.addingTimeInterval(8)
        while Date.now < deadline {
            guard close.exists else { break }
            let x = close.frame.minX
            if x >= window.midX || !places.isEmpty { places.append(x) }
            if places.count >= 8 { break }
            Thread.sleep(forTimeInterval: 0.05)
        }
        XCTAssertFalse(places.isEmpty, "the unfold didn't put the player beside the app")
        if let last = places.last {
            XCTAssert(places.allSatisfy { abs($0 - last) < 2 }, "the player slid in after the unfold: \(places)")
        }
        XCTAssert(close.exists, "the unfold closed the player")
        XCTAssertFalse(app.staticTexts["playerBarTitle"].exists, "no mini-player beside the player")
        XCTAssertNotNil(app.hittableTab("New"), "the app should be shown on the left")
    }

    // MARK: Helpers

    /// Taps the button with `identifier` that's on the display (the rail's; the pages kept off it have their own).
    @MainActor
    private func tapShown(_ identifier: String) {
        let button = app.buttons.matching(identifier: identifier).allElementsBoundByIndex.first { $0.isHittable }
        XCTAssertNotNil(button, "no \(identifier) on the display")
        button?.tap()
    }

    @MainActor
    private func start() throws {
        continueAfterFailure = true
        guard let path = ProcessInfo.processInfo.environment["NAVINX_LIVE"] else {
            throw XCTSkip("No login file (TEST_RUNNER_NAVINX_LIVE)")
        }
        login = try JSONDecoder().decode(Login.self, from: Data(contentsOf: URL(filePath: path)))
    }

    /// Opens now playing beside the app (signing in first if asked) and returns the window; skips where the
    /// window doesn't split.
    @MainActor
    private func openBesideTheApp(extra: [String] = []) throws -> CGRect {
        launch(["-UITestOpenPlayer"] + extra)
        if app.buttons["connect"].waitForExistence(timeout: 5) {
            signIn()
            launch(["-UITestOpenPlayer"] + extra)
        }
        let window = app.windows.firstMatch.frame
        let narrowest: CGFloat = extra.contains("-UITestSplitOnCover") ? 600 : 800
        guard window.width >= narrowest else { throw XCTSkip("Needs the split: the Duo's inner display or the turned Pro Max") }
        let close = app.buttons["nowPlayingClose"]
        XCTAssert(close.waitForExistence(timeout: 20), "now playing didn't open")
        sleep(2)
        XCTAssertGreaterThanOrEqual(close.frame.minX, window.midX, "the player should be beside the app")
        return window
    }

    /// The split's posture, the stand-in's turn, and the LRCLIB question already answered.
    @MainActor
    private func launch(_ arguments: [String]) {
        if app != nil, app.state != .notRunning { app.terminate() }
        app = XCUIApplication()
        var hinge = ["-UITestHinge", "open"]
        if let index = arguments.firstIndex(of: "-UITestHinge") { hinge = Array(arguments[index...index + 1]) }
        let rest = arguments.enumerated().filter { index, _ in
            guard let at = arguments.firstIndex(of: "-UITestHinge") else { return true }
            return index != at && index != at + 1
        }.map(\.element)
        app.launchArguments = hinge + ["-UITestOrientation", "left", "-lrclib_fallback", "<false/>"] + rest
        app.launch()
    }

    @MainActor
    private func signIn() {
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
}
