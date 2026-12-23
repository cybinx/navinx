@testable import AppCore
import Foundation
import SharedKit
import SubsonicKit
import Testing
@testable import Navinx

// The check's D3 and D6 (docs/log/check-2026-11-14.md), fixed in C71 part B on the owner's go.

@Suite("No window: D3 and D6")
@MainActor
struct NoWindowFixTests {
    // MARK: D3: offline mode only with something there to play

    @Test func outOfReachFavoritesAnswerUnreachableWithoutGoingOffline() {
        #expect(!IntentServices.looksOffline(for: .favorites(shuffle: false)))
        #expect(!IntentServices.goesOffline(for: .favorites(shuffle: true), downloaded: [Song(id: "1", title: "One")]))
    }

    @Test func outOfReachTheRestGoOfflineOnlyWithDownloadedSongs() {
        let some = [Song(id: "1", title: "One")]
        for request in [PlayRequest.album(id: "a", shuffle: false), .artist(id: "r", shuffle: true),
                        .playlist(id: "p", shuffle: false), .library] {
            #expect(IntentServices.looksOffline(for: request))
            #expect(!IntentServices.goesOffline(for: request, downloaded: []))
            #expect(IntentServices.goesOffline(for: request, downloaded: some))
        }
        // Resume plays what's in the player, as before.
        #expect(!IntentServices.looksOffline(for: .resume))
        #expect(IntentServices.goesOffline(for: .resume, downloaded: []))
    }

    @Test func aCarTapGoesOfflineOnlyIfItsListHasADownloadedSong() {
        let songs = CarContentSongs(parts: [[Song(id: "a", title: "A")], [Song(id: "b", title: "B"), Song(id: "c", title: "C")]])
        #expect(CarContentPages.playsOffline(songs, startAt: 2, isDownloaded: { $0 == "b" }))
        #expect(!CarContentPages.playsOffline(songs, startAt: 0, isDownloaded: { $0 == "b" }))
        #expect(!CarContentPages.playsOffline(nil, startAt: 0, isDownloaded: { _ in true }))
    }

    // MARK: D6: with no window, a late sign-in is applied

    @Test func withNoWindowASignInThatFinishesLateIsApplied() async {
        let (account, readiness) = Self.slowServer()
        var changes: [(PlaybackConnection, PlaybackConnection)] = []
        readiness.applyChange = { changes.append(($0, $1)) }
        readiness.hasWindow = { false }
        #expect(await readiness.ensureReady() == .unreachable(canGoOffline: false))
        await Self.wait { account.state == .authenticated && !changes.isEmpty }
        #expect(changes.last?.1.state == .authenticated)
        #expect(changes.last.map { PlaybackConnection.steps(from: $0.0, to: $0.1, windowless: true) } == [.connect(full: false)])
    }

    @Test func withAWindowTheWindowAppliesItAlone() async {
        let (account, readiness) = Self.slowServer()
        var changes = 0
        readiness.applyChange = { _, _ in changes += 1 }
        readiness.hasWindow = { true }
        _ = await readiness.ensureReady()
        await Self.wait { account.state == .authenticated }
        try? await Task.sleep(for: .milliseconds(200))
        #expect(account.state == .authenticated)
        #expect(changes == 0)
    }

    @Test func theRequestsOwnApplyIsntAppliedAgain() async {
        let (account, readiness) = Self.slowServer(delay: .zero)
        var changes = 0
        readiness.applyChange = { _, _ in changes += 1 }
        readiness.hasWindow = { false }
        #expect(await readiness.ensureReady() == .online)
        try? await Task.sleep(for: .milliseconds(300))
        #expect(account.state == .authenticated)
        #expect(changes == 0)
    }

    /// An account saved as signed in, whose server answers `ping` after `delay`; the request waits 150 ms.
    private static func slowServer(delay: Duration = .milliseconds(600)) -> (AccountModel, PlaybackReadiness) {
        let defaults = UserDefaults(suiteName: "NoWindowFixTests.\(UUID().uuidString)")!
        let store = ProfileStore(defaults: defaults, secrets: InMemorySecretStore())
        let profile = store.save(ServerProfile(serverURL: "https://music.example", username: "u"), password: "pw")
        store.setActive(profile, password: "pw")
        let account = AccountModel(
            store: store, transport: SlowPing(delay: delay), verifyAttempts: 1, verifyTimeout: .seconds(3),
            retryDelay: .milliseconds(1)
        )
        let readiness = PlaybackReadiness(account: account) {}
        readiness.isBeforeFirstUnlock = { false }
        readiness.limit = .milliseconds(150)
        return (account, readiness)
    }

    private static func wait(_ condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(4)
        while !condition(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(50)) }
    }
}

/// A server whose `ping` answers ok after a while.
private final class SlowPing: HTTPTransport, @unchecked Sendable {
    let delay: Duration

    init(delay: Duration) {
        self.delay = delay
    }

    func get(_ url: URL, timeout: TimeInterval) async throws -> (Data, HTTPURLResponse) {
        try await Task.sleep(for: delay)
        let body = #"{"subsonic-response":{"status":"ok","version":"1.16.1","type":"navidrome","serverVersion":"0.64.2","openSubsonic":true}}"#
        return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}
