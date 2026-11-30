import XCTest

/// The iPhone Duo's cover display, upright (C87): the folded circle and the page's strip group. Home's and the
/// Library's two buttons stay put while the mini-player folds (only the album page's group folds into Search);
/// the circle's long press opens its controls with the art moving left and closes them again; the circle
/// returns after the rail goes and comes back (a posture flip) with the page still scrolled; holding the
/// folded Search spreads the group out again and parks the circle under the rail, and a scroll brings it
/// back. Run it on the Duo's cover display with `TEST_RUNNER_NAVINX_DUO=1` and a login file in
/// `TEST_RUNNER_NAVINX_LIVE`; it skips elsewhere. Plays nothing itself (the mini-player's song is the one the
/// app keeps, D81). The motion itself is checked on films (`TEST_RUNNER_NAVINX_MARKS` times the steps).
final class DuoCircleUITests: XCTestCase {
    private struct Login: Decodable { let url: String; let username: String; let password: String }

    private var app: XCUIApplication!
    private var login: Login!

    /// The gear and its neighbour never move or vanish while the mini-player folds and unfolds (they were
    /// gathered as if they were the album's group, gone for 0.6 s, and snapped back). Home folds by two flicks;
    /// the Library's page is too short to scroll on the made-up server, so it folds by `-UITestDuoFoldCycle`
    /// (fold, unfold, fold, unfold, 3 s apart; on Home, at its top, the page's own report unfolds it at once).
    @MainActor
    func testHomeAndLibraryButtonsStayPutDuringAFold() throws {
        try start()
        launch([])
        signInIfAsked()
        guard app.windows.firstMatch.frame.width < 800 else { throw XCTSkip("The strip is the cover display's") }
        for (tab, gear) in [("Home", "settingsGear"), ("Library", "librarySettingsGear")] {
            launch(tab == "Home" ? [] : ["-UITestDuoFoldCycle"])
            if tab != "Home" {
                let button = app.buttons.matching(NSPredicate(format: "label == %@", tab)).allElementsBoundByIndex.first { $0.isHittable }
                XCTAssertNotNil(button, "the \(tab) tab")
                button?.tap()
            }
            let button = app.buttons[gear]
            XCTAssert(button.waitForExistence(timeout: 10), "\(tab)'s gear")
            let before = button.frame
            mark("\(tab) cycle")
            if tab == "Home" {
                sleep(2)
                app.windows.firstMatch.swipeUp(velocity: .fast)
                app.windows.firstMatch.swipeUp(velocity: .fast)
            }
            // Watched through the folds and unfolds.
            let end = Date.now.addingTimeInterval(tab == "Home" ? 3 : 13)
            var folded = false
            while Date.now < end {
                XCTAssert(button.exists, "\(tab)'s gear vanished")
                let frame = button.frame
                XCTAssert(abs(frame.midX - before.midX) < 1 && abs(frame.midY - before.midY) < 1 && abs(frame.width - before.width) < 1,
                          "\(tab)'s gear moved: \(before) to \(frame)")
                folded = folded || app.buttons["duoPlayerBarCircle"].exists
            }
            XCTAssert(folded, "the mini-player never folded on \(tab)")
        }
    }

    /// The long press opens Previous, Play/Pause and Next out of the circle's own glass, which widens to the
    /// left as the art slides there, 5 % bigger while open (C92). A control used leaves them open; the first scroll
    /// closes them and scrolls the page too (C92, D273); a tap on the open row's art closes them.
    @MainActor
    func testControlsOpenWithTheArtMovingLeft() throws {
        try start()
        launch([])
        signInIfAsked()
        let window = app.windows.firstMatch
        guard window.frame.width < 800 else { throw XCTSkip("The circle is the cover display's") }
        window.swipeUp(velocity: .fast)
        window.swipeUp(velocity: .fast)
        let circle = app.buttons["duoPlayerBarCircle"]
        XCTAssert(circle.waitForExistence(timeout: 5), "two flicks down didn't fold the mini-player")
        sleep(1)
        let rest = circle.frame
        mark("press")
        circle.press(forDuration: 0.5)
        let next = app.buttons["duoCircleControlsNext"]
        XCTAssert(next.waitForExistence(timeout: 2), "the long press didn't open the controls")
        sleep(1)
        let open = circle.frame
        XCTAssert(open.width > rest.width + 60, "the circle's glass should widen into the row: \(rest) to \(open)")
        XCTAssertEqual(open.height / rest.height, 1.05, accuracy: 0.02, "held open it's 5 % bigger: \(rest) to \(open)")
        XCTAssert(abs(open.maxX - rest.maxX) < 3, "the row grows to the left, out of the circle: \(rest) to \(open)")
        XCTAssert(next.frame.maxX <= open.maxX + 1 && next.frame.minX >= open.minX, "the buttons sit in the circle's glass")
        let previous = app.buttons["duoCircleControlsPrevious"]
        XCTAssert(previous.exists && app.buttons["duoCircleControlsPlayPause"].exists)
        XCTAssert(previous.frame.height < 44, "the buttons are sized to the circle")
        // C92: a control used leaves the row open.
        mark("next")
        next.tap()
        sleep(1)
        XCTAssert(next.exists && next.isHittable, "pressing Next leaves the controls open")
        // The first scroll closes them and moves the page with the same touch.
        let text = app.staticTexts.allElementsBoundByIndex.prefix(60).first { $0.isHittable && $0.frame.minY > 150 && $0.frame.maxX < 300 }
        let before = text?.frame.minY
        mark("scroll")
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.45))
            .press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.6)))
        XCTAssert(next.waitForNonExistence(timeout: 2), "a scroll should close the controls")
        if let text, let before {
            XCTAssert(!text.exists || abs(text.frame.minY - before) > 20, "the same scroll moves the page")
        } else {
            XCTFail("no text on the page to watch")
        }
        sleep(1)
        let circleNow = app.buttons["duoPlayerBarCircle"]
        if circleNow.exists {
            XCTAssert(abs(circleNow.frame.width - rest.width) < 1, "the circle back to its size")
        }
    }

    /// C92 (D273): a tab in the rail held down (the system's press lens grows it) never runs into the circle: the
    /// circle rises out of its way and comes back down after. The motion is checked on the film (`mark`).
    @MainActor
    func testHeldTabKeepsClearOfTheCircle() throws {
        try start()
        launch([])
        signInIfAsked()
        let window = app.windows.firstMatch
        guard window.frame.width < 800 else { throw XCTSkip("The circle is the cover display's") }
        window.swipeUp(velocity: .fast)
        window.swipeUp(velocity: .fast)
        let circle = app.buttons["duoPlayerBarCircle"]
        XCTAssert(circle.waitForExistence(timeout: 5), "two flicks down didn't fold the mini-player")
        sleep(1)
        let rest = circle.frame
        guard let home = app.hittableTab("Home") else { return XCTFail("no Home tab in the rail") }
        mark("hold tab")
        home.press(forDuration: 2.0)
        mark("let go")
        sleep(1)
        XCTAssert(abs(circle.frame.minY - rest.minY) < 1, "the circle back in its place: \(rest) to \(circle.frame)")
    }

    /// The rail going and coming back (`-UITestRailFlip`, the Duo opened and closed again) with the page still
    /// scrolled down: the circle comes back on its own.
    @MainActor
    func testCircleReturnsAfterAFlip() throws {
        try start()
        launch(["-UITestRailFlip"])
        signInIfAsked()
        let window = app.windows.firstMatch
        guard window.frame.width < 800 else { throw XCTSkip("The circle is the cover display's") }
        window.swipeUp(velocity: .fast)
        window.swipeUp(velocity: .fast)
        let circle = app.buttons["duoPlayerBarCircle"]
        XCTAssert(circle.waitForExistence(timeout: 5), "two flicks down didn't fold the mini-player")
        mark("flip")
        // The flip comes 2 s after the circle lands: the circle goes (the system's mini-player is back while the
        // rail is away, about 1.9 s) and comes back with the page still scrolled. (XCUITest doesn't see the short
        // time away: it waits for the app to settle, and the mini-player's title keeps moving. The app's `duo` log
        // shows it: "UITestRailFlip: away", "back", "duo rail back, page at …", "duo fold".)
        sleep(7)
        XCTAssert(circle.waitForExistence(timeout: 3), "the circle should come back with the page still scrolled")
        XCTAssert(app.staticTexts["playerBarTitle"].waitForNonExistence(timeout: 3), "the mini-player folded again")
    }

    /// Holding the folded Search spreads the album's group out again and parks the circle under the rail; a
    /// tap on Search still opens the filter; a scroll folds the group and brings the circle back.
    @MainActor
    func testHoldingSearchBringsTheButtonsBack() throws {
        try start()
        launch(["-UITestOpenLink", "navinx://album/al2"])
        signInIfAsked()
        let window = app.windows.firstMatch
        guard window.frame.width < 800 else { throw XCTSkip("The strip is the cover display's") }
        let search = app.buttons["Search in album"]
        let more = app.buttons["More options"]
        XCTAssert(search.waitForExistence(timeout: 15), "the album page didn't open")
        window.swipeUp(velocity: .fast)
        window.swipeUp(velocity: .fast)
        let circle = app.buttons["duoPlayerBarCircle"]
        XCTAssert(circle.waitForExistence(timeout: 5), "two flicks down didn't fold the mini-player")
        XCTAssert(more.waitForNonExistence(timeout: 3), "the group folds into Search")
        sleep(1)
        mark("hold")
        search.press(forDuration: 0.8)
        XCTAssert(more.waitForExistence(timeout: 3) && more.isHittable, "holding Search should bring the buttons back")
        XCTAssert(app.buttons["duoPlayerBarParked"].waitForExistence(timeout: 2) && !circle.exists, "the circle parks under the rail")
        XCTAssertFalse(app.textFields["Filter tracks..."].exists, "the hold isn't a tap")
        XCTAssertFalse(app.staticTexts["playerBarTitle"].exists, "the mini-player stays folded")
        sleep(1)
        mark("scroll")
        window.swipeUp(velocity: .slow)
        XCTAssert(circle.waitForExistence(timeout: 3), "a scroll should bring the circle back")
        XCTAssert(more.waitForNonExistence(timeout: 3), "and fold the group into Search again")
        sleep(1)
        search.tap()
        XCTAssert(app.textFields["Filter tracks..."].waitForExistence(timeout: 5), "a tap on Search still opens the filter")
        search.tap()
    }

    @MainActor
    private func start() throws {
        continueAfterFailure = true
        let env = ProcessInfo.processInfo.environment
        guard env["NAVINX_DUO"] != nil else { throw XCTSkip("Not the iPhone Duo (TEST_RUNNER_NAVINX_DUO)") }
        guard let path = env["NAVINX_LIVE"] else { throw XCTSkip("No login file (TEST_RUNNER_NAVINX_LIVE)") }
        login = try JSONDecoder().decode(Login.self, from: Data(contentsOf: URL(filePath: path)))
    }

    @MainActor
    private func launch(_ arguments: [String]) {
        if app != nil, app.state != .notRunning { app.terminate() }
        app = XCUIApplication()
        app.launchArguments = arguments
        app.launch()
    }

    /// Signs in if the app is at the login screen.
    @MainActor
    private func signInIfAsked() {
        // A first sign-in without a `-UITest…` argument offers the import over Home: "Not now".
        let later = app.buttons.matching(NSPredicate(format: "label == 'Not now'")).firstMatch
        guard app.buttons["connect"].waitForExistence(timeout: 5) else {
            XCTAssert(app.staticTexts["playerBarTitle"].waitForExistence(timeout: 20))
            if later.waitForExistence(timeout: 2) { later.tap() }
            sleep(2)
            return
        }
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
        if later.waitForExistence(timeout: 3) { later.tap() }
        sleep(1)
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
