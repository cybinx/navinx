@testable import AppCore
import Foundation
import PlaybackKit
import SharedKit
import SubsonicKit
import Synchronization
import Testing

// C76 (D255): a toast when the connection is slow.

/// `showNow` checked: `#expect` can't call a mutating method itself.
private func expectShown(
    _ expected: Bool, _ rule: inout SlowConnectionRule, at time: ContinuousClock.Instant,
    _ situation: SlowConnectionRule.Situation, sourceLocation: SourceLocation = #_sourceLocation
) {
    let shown = rule.showNow(at: time, situation)
    #expect(shown == expected, sourceLocation: sourceLocation)
}

@Suite("Slow connection: the rule")
struct SlowConnectionRuleTests {
    private let start = ContinuousClock.now
    private var online: SlowConnectionRule.Situation {
        SlowConnectionRule.Situation(
            isOnline: true, isSigningIn: false, isServerFailing: false, hasNetwork: true, hasWindow: true,
            offlineSince: nil, windowSince: nil
        )
    }

    private func at(_ seconds: Double) -> ContinuousClock.Instant { start + .seconds(seconds) }

    @Test func aSixSecondAnswerShowsIt() {
        var rule = SlowConnectionRule()
        rule.requestAnswered(after: .seconds(6), at: at(6))
        expectShown(true, &rule, at: at(6), online)
    }

    @Test func aTwoSecondAnswerDoesnt() {
        var rule = SlowConnectionRule()
        rule.requestAnswered(after: .seconds(2), at: at(2))
        expectShown(false, &rule, at: at(2), online)
        rule.requestAnswered(after: .seconds(5), at: at(5))
        expectShown(false, &rule, at: at(5), online)
    }

    @Test func aStallOverThreeSecondsShowsIt() {
        var rule = SlowConnectionRule()
        rule.waitBegan(.stall, isStreamed: true, at: at(0))
        #expect(rule.waitDue == at(3))
        expectShown(false, &rule, at: at(2.9), online)
        expectShown(true, &rule, at: at(3), online)
    }

    @Test func aSongsStartOverFiveSecondsShowsIt() {
        var rule = SlowConnectionRule()
        rule.waitBegan(.start, isStreamed: true, at: at(0))
        expectShown(false, &rule, at: at(4.9), online)
        expectShown(true, &rule, at: at(5), online)
    }

    @Test func aWaitThatEndsInTimeDoesnt() {
        var rule = SlowConnectionRule()
        rule.waitBegan(.stall, isStreamed: true, at: at(0))
        rule.waitEnded()
        #expect(rule.waitDue == nil)
        expectShown(false, &rule, at: at(10), online)
    }

    @Test func aDownloadedSongsStallDoesnt() {
        var rule = SlowConnectionRule()
        rule.waitBegan(.stall, isStreamed: false, at: at(0))
        #expect(rule.waitDue == nil)
        expectShown(false, &rule, at: at(60), online)
    }

    @Test func offlineModeDoesnt() {
        var offline = online
        offline.isOnline = false
        var rule = SlowConnectionRule()
        rule.requestAnswered(after: .seconds(6), at: at(6))
        expectShown(false, &rule, at: at(6), offline)
        rule.waitBegan(.stall, isStreamed: true, at: at(10))
        expectShown(false, &rule, at: at(20), offline)
    }

    @Test func justAfterASwitchToOfflineModeDoesnt() {
        var back = online
        back.offlineSince = at(0)
        var rule = SlowConnectionRule()
        rule.requestAnswered(after: .seconds(6), at: at(20))
        expectShown(false, &rule, at: at(20), back)
        rule.requestAnswered(after: .seconds(6), at: at(30))
        expectShown(true, &rule, at: at(30), back)
    }

    @Test func aSignInAFailingServerNoNetworkOrNoWindowDoesnt() {
        for change in [
            { (s: inout SlowConnectionRule.Situation) in s.isSigningIn = true },
            { $0.isServerFailing = true },
            { $0.hasNetwork = false },
            { $0.hasWindow = false },
        ] {
            var situation = online
            change(&situation)
            var rule = SlowConnectionRule()
            rule.requestAnswered(after: .seconds(6), at: at(6))
            expectShown(false, &rule, at: at(6), situation)
        }
    }

    @Test func theSecondWithinTenMinutesDoesntOneAfterDoes() {
        var rule = SlowConnectionRule()
        rule.requestAnswered(after: .seconds(6), at: at(0))
        expectShown(true, &rule, at: at(0), online)
        rule.requestAnswered(after: .seconds(8), at: at(10))
        expectShown(false, &rule, at: at(10), online)
        rule.waitBegan(.stall, isStreamed: true, at: at(100))
        expectShown(false, &rule, at: at(200), online)
        rule.waitEnded()
        rule.requestAnswered(after: .seconds(6), at: at(599))
        expectShown(false, &rule, at: at(599), online)
        rule.requestAnswered(after: .seconds(6), at: at(600))
        expectShown(true, &rule, at: at(600), online)
    }

    /// A request sent before the window came to the front may have waited out a suspended app.
    @Test func anAnswerToARequestSentBeforeTheWindowCameBackDoesnt() {
        var back = online
        back.windowSince = at(100)
        var rule = SlowConnectionRule()
        rule.requestAnswered(after: .seconds(60), at: at(101))
        expectShown(false, &rule, at: at(101), back)
        rule.requestAnswered(after: .seconds(6), at: at(107))
        expectShown(true, &rule, at: at(107), back)
    }

    @Test func aSlowAnswerCountsOnlyAsItComes() {
        var rule = SlowConnectionRule()
        rule.requestAnswered(after: .seconds(6), at: at(0))
        var signingIn = online
        signingIn.isSigningIn = true
        expectShown(false, &rule, at: at(0), signingIn)
        // Not kept for later.
        expectShown(false, &rule, at: at(1), online)
    }

    /// A request that fails (never answered), or a gateway's 502, reaches the rule as nothing: the account
    /// forwards only answers, with how long they took.
    @MainActor
    @Test func aFailedRequestDoesnt() async throws {
        let name = "SlowConnectionRuleTests.\(UUID().uuidString)"
        let store = ProfileStore(defaults: UserDefaults(suiteName: name)!, secrets: InMemorySecretStore())
        let profile = store.save(ServerProfile(serverURL: "https://music.example", username: "u"), password: "pw")
        store.setActive(profile, password: "pw")
        let server = LateServer()
        let account = AccountModel(
            store: store, transport: server, verifyAttempts: 1, verifyTimeout: .seconds(2), retryDelay: .milliseconds(1),
            reconnectInterval: .seconds(60), dropTiming: .standard
        )
        await account.start()
        #expect(account.state == .authenticated)
        var answers: [Duration] = []
        account.onAnswered = { after, _ in answers.append(after) }

        server.delay.withLock { $0 = .milliseconds(300) }
        _ = try await account.client?.ping()
        #expect(await Self.within(.seconds(2)) { answers.count == 1 })
        #expect(answers.first.map { $0 >= .milliseconds(300) } == true)

        server.delay.withLock { $0 = .zero }
        server.isUp.withLock { $0 = false }
        _ = try? await account.client?.ping()
        server.isUp.withLock { $0 = true }
        server.status.withLock { $0 = 502 }
        _ = try? await account.client?.ping()
        try await Task.sleep(for: .milliseconds(300))
        #expect(answers.count == 1)
    }

    private static func within(_ limit: Duration, _ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + limit
        while !condition(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(20)) }
        return condition()
    }
}

/// A server that answers late, not at all, or with a gateway's status.
private final class LateServer: HTTPTransport, Sendable {
    let delay = Mutex<Duration>(.zero)
    let isUp = Mutex(true)
    let status = Mutex(200)

    func get(_ url: URL, timeout: TimeInterval) async throws -> (Data, HTTPURLResponse) {
        try await Task.sleep(for: delay.withLock { $0 })
        guard isUp.withLock({ $0 }) else { throw URLError(.cannotConnectToHost) }
        let status = status.withLock { $0 }
        let body = status == 200
            ? #"{"subsonic-response":{"status":"ok","version":"1.16.1","type":"navidrome","serverVersion":"0.64.2","openSubsonic":true}}"#
            : "Bad Gateway"
        return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}
