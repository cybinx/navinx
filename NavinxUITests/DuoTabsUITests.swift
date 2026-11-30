import XCTest

/// C88: the Duo's split (now playing beside the app on the inner display). The tab bar shrinks to about 70% on a
/// scroll down and comes back only at the top of the page (C92); a fold and an unfold with the player open keep the app on the tab
/// that was last selected. Run it on the Duo with the Open posture (`TEST_RUNNER_NAVINX_DUO=1`), or on an iPhone
/// Pro Max turned on its side as the split's stand-in (`TEST_RUNNER_NAVINX_STANDIN=1`, which adds
/// `-UITestOrientation left`); it skips elsewhere. (Its drags are by coordinates, which may not land on the Duo's
/// inner display, `docs/gotchas.md`: the stand-in is where it has run.) Needs `TEST_RUNNER_NAVINX_LIVE` (a login file; a made-up local
/// server is enough) and plays nothing itself.
final class DuoTabsUITests: XCTestCase {
    private struct Login: Decodable { let url: String; let username: String; let password: String }

    private var app: XCUIApplication!
    private var login: Login!
    /// The arguments that put the app in the split: the faked open hinge, and on the stand-in its turn.
    private var split: [String] = []

    /// Scrolled down beside the player the bar shrinks to about 0.70 of its height, its foot kept; a little back up
    /// it stays so, and at the top it's whole again (C92).
    @MainActor
    func testTabBarShrinksToSeventyPercent() throws {
        try start()
        launch(split + ["-UITestOpenPlayer"])
        let close = app.buttons["nowPlayingClose"]
        XCTAssert(close.waitForExistence(timeout: 30), "now playing didn't open")
        sleep(2)
        let window = app.windows.firstMatch.frame
        guard window.width >= 800 else { throw XCTSkip("Not in the split (needs the inner display or the stand-in)") }
        guard let tab = app.hittableTab("New") else { return XCTFail("no tabs beside the player") }
        let rest = tab.frame
        // Drags in the app's half, left of the hinge (the player has its own scroll views; XCUITest picked one it
        // couldn't swipe). Up to three tries each way.
        let half = app.windows.firstMatch
        func drag(from: CGFloat, to: CGFloat) {
            half.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: from))
                .press(forDuration: 0.05, thenDragTo: half.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: to)))
        }
        func barHeight() -> CGFloat { app.hittableTab("New")?.frame.height ?? 0 }
        for _ in 0..<3 where barHeight() > rest.height - 2 {
            drag(from: 0.7, to: 0.3)
            sleep(2)
        }
        let shrunk = app.hittableTab("New")?.frame ?? .zero
        XCTAssertEqual(shrunk.height / rest.height, 0.70, accuracy: 0.04, "scrolled down, the bar is about 70%")
        XCTAssertEqual(shrunk.maxY, rest.maxY, accuracy: 3, "the bar shrinks toward its foot")
        // C92 (D272): a scroll back up short of the top keeps it small (further down first, then a short way up).
        drag(from: 0.7, to: 0.3)
        sleep(2)
        drag(from: 0.5, to: 0.58)
        sleep(2)
        XCTAssertEqual(barHeight() / rest.height, 0.70, accuracy: 0.04, "scrolled up a little, the bar stays small")
        for _ in 0..<6 where barHeight() < rest.height - 1 {
            drag(from: 0.35, to: 0.9)
            sleep(2)
        }
        XCTAssertEqual(barHeight(), rest.height, accuracy: 1, "back at the top, the bar is whole")
        XCTAssert(close.exists, "scrolling beside the player shouldn't close it")
    }

    /// C92: the page in the app's half keeps scrolling beside the player, drag after drag, both ways (the owner saw
    /// it stop moving after the split opened). Each drag must move a text in the half.
    @MainActor
    func testPageKeepsScrollingBesideThePlayer() throws {
        try start()
        // On the stand-in, without the turned phone's side insets, as the inner display is (no rail).
        launch(split + ["-UITestOpenPlayer"] + (split.contains("-UITestOrientation") ? ["-UITestNoRail"] : []))
        let close = app.buttons["nowPlayingClose"]
        XCTAssert(close.waitForExistence(timeout: 30), "now playing didn't open")
        sleep(2)
        let window = app.windows.firstMatch.frame
        guard window.width >= 800 else { throw XCTSkip("Not in the split (needs the inner display or the stand-in)") }
        let half = app.windows.firstMatch
        /// A text in the app's half, away from its edges, and where it is.
        func marker() -> (label: String, y: CGFloat)? {
            let limit = window.width / 2 - 20
            for text in app.staticTexts.allElementsBoundByIndex.prefix(80) {
                let frame = text.frame
                guard frame.minX > 20, frame.maxX < limit, frame.minY > 140, frame.maxY < window.height - 140,
                      !text.label.isEmpty, text.isHittable else { continue }
                return (text.label, frame.minY)
            }
            return nil
        }
        func y(of label: String) -> CGFloat? {
            app.staticTexts.matching(NSPredicate(format: "label == %@", label)).allElementsBoundByIndex
                .first { $0.isHittable }?.frame.minY
        }
        var stuck = 0
        for step in 0..<24 {
            guard let before = marker() else {
                print("C92 TREE\n" + app.debugDescription)
                XCTFail("no text in the app's half at step \(step)"); break
            }
            let down = step % 4 < 2
            let from: CGFloat = down ? 0.6 : 0.35, to: CGFloat = down ? 0.35 : 0.6
            half.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: from))
                .press(forDuration: 0.05, thenDragTo: half.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: to)))
            sleep(1)
            let after = y(of: before.label)
            // Gone from view counts as moved (a long drag takes it off the half).
            if let after, abs(after - before.y) < 20 {
                stuck += 1
                print("C92 scroll step \(step): \(before.label) stayed at \(before.y) (now \(String(describing: after)))")
            } else {
                print("C92 scroll step \(step): moved \(before.y) -> \(String(describing: after))")
            }
        }
        XCTAssertEqual(stuck, 0, "every drag in the app's half scrolls its page")
        XCTAssert(close.exists, "scrolling beside the player shouldn't close it")
    }

    /// With the player beside the app, Library selected, then folded (the player full screen) and unfolded again:
    /// the app on the left half is still on Library, and the player still open.
    @MainActor
    func testPostureFlipKeepsTheLastTab() throws {
        try start()
        // 3 s after the open the hinge closes, 4 s later it opens again (`-UITestHingeThen`).
        launch(split + ["-UITestOpenPlayer", "-UITestHingeThen", "closed"])
        let close = app.buttons["nowPlayingClose"]
        XCTAssert(close.waitForExistence(timeout: 30), "now playing didn't open")
        let window = app.windows.firstMatch.frame
        guard window.width >= 800 else { throw XCTSkip("Not in the split (needs the inner display or the stand-in)") }
        guard let library = app.hittableTab("Library") else { return XCTFail("no tabs beside the player") }
        library.tap()
        XCTAssert(library.isSelected, "Library selected beside the player")
        // Folded: the player over the whole window, the tabs out of reach.
        let folded = Date.now.addingTimeInterval(6)
        while app.hittableTab("Library") != nil, Date.now < folded { usleep(200_000) }
        XCTAssertNil(app.hittableTab("Library"), "folded: the player over the whole window")
        XCTAssert(close.exists, "folding closed now playing")
        // Unfolded again: the app back on the left half, on Library.
        let unfolded = Date.now.addingTimeInterval(7)
        while app.hittableTab("Library") == nil, Date.now < unfolded { usleep(200_000) }
        guard let again = app.hittableTab("Library") else { return XCTFail("unfolded: no tabs beside the player") }
        XCTAssert(again.isSelected, "unfolded: the app on the tab last selected")
        XCTAssert(close.exists, "unfolding closed now playing")
    }

    @MainActor
    private func start() throws {
        continueAfterFailure = true
        let env = ProcessInfo.processInfo.environment
        let standIn = env["NAVINX_STANDIN"] != nil
        guard env["NAVINX_DUO"] != nil || standIn else {
            throw XCTSkip("Neither the Duo (TEST_RUNNER_NAVINX_DUO) nor the stand-in (TEST_RUNNER_NAVINX_STANDIN)")
        }
        guard let path = env["NAVINX_LIVE"] else { throw XCTSkip("No login file (TEST_RUNNER_NAVINX_LIVE)") }
        login = try JSONDecoder().decode(Login.self, from: Data(contentsOf: URL(filePath: path)))
        split = ["-UITestHinge", "open"] + (standIn ? ["-UITestOrientation", "left"] : [])
        launch([])
        if app.buttons["connect"].waitForExistence(timeout: 5) { signIn() }
    }

    @MainActor
    private func launch(_ arguments: [String]) {
        if app != nil, app.state != .notRunning { app.terminate() }
        app = XCUIApplication()
        app.launchArguments = arguments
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
