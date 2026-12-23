@testable import AppCore
import Foundation
import PlaybackKit
import SharedKit
import SubsonicKit
import Synchronization
import Testing
@testable import Navinx

// C73 (D245): the server stops answering while the app runs, and the app goes to its downloads by itself.

@Suite("Server drop: the rule")
struct ServerDropRuleTests {
    private let start = ContinuousClock.now
    private let online = ServerDropRule.Situation(isOnline: true, isSigningIn: false, hasDownloads: true)

    private func at(_ seconds: Double) -> ContinuousClock.Instant { start + .seconds(seconds) }

    @Test func aFailureWithNoAnswerForTenSecondsSwitches() {
        var rule = ServerDropRule()
        #expect(!rule.isWatching)
        rule.requestFailed(at: at(0))
        // Later failures don't move the start.
        rule.requestFailed(at: at(4))
        #expect(rule.isWatching)
        #expect(!rule.shouldSwitch(at: at(9.9), online))
        #expect(rule.shouldSwitch(at: at(10), online))
    }

    @Test func anAnswerInBetweenClears() {
        var rule = ServerDropRule()
        rule.requestFailed(at: at(0))
        rule.serverAnswered(at: at(8))
        #expect(!rule.isWatching)
        #expect(!rule.shouldSwitch(at: at(12), online))
        // A new failure starts its own ten seconds.
        rule.requestFailed(at: at(12))
        #expect(!rule.shouldSwitch(at: at(21), online))
        #expect(rule.shouldSwitch(at: at(22), online))
    }

    @Test func withNoDownloadsItNeverSwitches() {
        var rule = ServerDropRule()
        rule.requestFailed(at: at(0))
        rule.pathChanged(hasPath: false, at: at(0))
        let none = ServerDropRule.Situation(isOnline: true, isSigningIn: false, hasDownloads: false)
        #expect(!rule.shouldSwitch(at: at(600), none))
    }

    @Test func noNetworkPathSwitchesAfterTheGraceEvenInTheHold() {
        var rule = ServerDropRule()
        rule.cameBackOnline(at: at(0))
        rule.pathChanged(hasPath: false, at: at(1))
        #expect(rule.isWatching)
        #expect(!rule.shouldSwitch(at: at(3.9), online))
        #expect(rule.shouldSwitch(at: at(4), online))
        // A path again in the grace: nothing.
        rule.pathChanged(hasPath: false, at: at(10))
        rule.pathChanged(hasPath: true, at: at(11))
        #expect(!rule.isWatching)
        #expect(!rule.shouldSwitch(at: at(20), online))
    }

    @Test func backOnlineItHoldsThirtySeconds() {
        var rule = ServerDropRule()
        rule.cameBackOnline(at: at(0))
        rule.requestFailed(at: at(1))
        #expect(!rule.shouldSwitch(at: at(11), online))
        #expect(!rule.shouldSwitch(at: at(29.9), online))
        #expect(rule.shouldSwitch(at: at(30), online))
        // A sign-in or another server forgets the hold.
        rule.startOver()
        rule.cameBackOnline(at: at(100))
        rule.startOver()
        rule.requestFailed(at: at(101))
        #expect(rule.shouldSwitch(at: at(111), online))
    }

    @Test func onlyTheNetworksFailuresCount() {
        for code in [URLError.cannotConnectToHost, .timedOut, .networkConnectionLost, .notConnectedToInternet,
                     .cannotFindHost, .dnsLookupFailed, .secureConnectionFailed] {
            #expect(ServerDropRule.isFailure(URLError(code)))
        }
        #expect(ServerDropRule.isFailure(SubsonicError.timedOut))
        #expect(ServerDropRule.isFailure(SubsonicError.cannotConnect))
        // A cancel, a refused certificate, a wrong password and the server's own answers don't.
        #expect(!ServerDropRule.isFailure(URLError(.cancelled)))
        #expect(!ServerDropRule.isFailure(CancellationError()))
        #expect(!ServerDropRule.isFailure(URLError(.serverCertificateUntrusted)))
        #expect(!ServerDropRule.isFailure(URLError(.clientCertificateRejected)))
        #expect(!ServerDropRule.isFailure(SubsonicError.unauthorized))
        #expect(!ServerDropRule.isFailure(SubsonicError.api(code: 40, message: nil)))
        #expect(!ServerDropRule.isFailure(SubsonicError.server(status: 500)))
        #expect(!ServerDropRule.isFailure(SubsonicError.invalidResponse))
    }

    /// A gateway up with the server behind it down answers 502, 503 or 504: failures, like the network's.
    /// Every other status is the server answering.
    @Test func aGatewaysNoAnswerIsAFailure() {
        for status in [502, 503, 504] {
            #expect(ServerDropRule.outcome(status: status, error: nil) == .failed, "\(status)")
            #expect(ServerDropRule.isFailure(SubsonicError.server(status: status)), "\(status)")
        }
        for status in [500, 404, 401, 200] {
            #expect(ServerDropRule.outcome(status: status, error: nil) == .answered, "\(status)")
        }
        #expect(ServerDropRule.outcome(status: nil, error: URLError(.cannotConnectToHost)) == .failed)
        #expect(ServerDropRule.outcome(status: nil, error: URLError(.cancelled)) == .neither)
    }

    /// The probe is judged the same way: a gateway answering every request, `ping` too, with 502 doesn't
    /// clear the failures, so the app still goes to its downloads.
    @MainActor
    @Test func aGatewayAnsweringThePingWith502StillSwitches() async throws {
        let name = "ServerDropRuleTests.\(UUID().uuidString)"
        let store = ProfileStore(defaults: UserDefaults(suiteName: name)!, secrets: InMemorySecretStore())
        let profile = store.save(ServerProfile(serverURL: "https://music.example", username: "u"), password: "pw")
        store.setActive(profile, password: "pw")
        let server = SwitchedServer()
        let fast = ServerDropRule.Timing(
            switchAfter: .milliseconds(300), noPathGrace: .milliseconds(100), holdAfterReturn: .seconds(5),
            probeEvery: .milliseconds(60), noAnswerAfter: .seconds(2)
        )
        let account = AccountModel(
            store: store, transport: server, verifyAttempts: 1, verifyTimeout: .seconds(2), retryDelay: .milliseconds(1),
            reconnectInterval: .seconds(60), dropTiming: fast
        )
        account.hasDownloads = { _ in true }
        await account.start()
        #expect(account.state == .authenticated)

        server.gatewayStatus.withLock { $0 = 502 }
        _ = try? await account.client?.ping()
        let deadline = ContinuousClock.now + .seconds(3)
        while account.state != .offlineMode, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        #expect(account.state == .offlineMode)
    }

    @Test func nothingDuringASignInOrWhenNotOnline() {
        var rule = ServerDropRule()
        rule.requestFailed(at: at(0))
        rule.pathChanged(hasPath: false, at: at(0))
        #expect(!rule.shouldSwitch(at: at(60), .init(isOnline: true, isSigningIn: true, hasDownloads: true)))
        #expect(!rule.shouldSwitch(at: at(60), .init(isOnline: false, isSigningIn: false, hasDownloads: true)))
        #expect(rule.shouldSwitch(at: at(60), online))
    }
}

@Suite("Server drop: the car")
@MainActor
struct ServerDropCarTests {
    /// The car follows the account (C71): an automatic switch reaches its content as a `.library` change
    /// (the pages filled again in place), not a `.state` one.
    @Test func anAutomaticSwitchReachesTheCarAsALibraryChange() async throws {
        let name = "ServerDropCarTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        let folder = URL.temporaryDirectory.appending(path: name)
        let store = ProfileStore(defaults: defaults, secrets: InMemorySecretStore())
        let profile = store.save(ServerProfile(serverURL: "https://music.example", username: "u"), password: "pw")
        store.setActive(profile, password: "pw")
        let server = SwitchedServer()
        let fast = ServerDropRule.Timing(
            switchAfter: .milliseconds(300), noPathGrace: .milliseconds(100), holdAfterReturn: .seconds(5),
            probeEvery: .milliseconds(60), noAnswerAfter: .seconds(2)
        )
        let account = AccountModel(
            store: store, transport: server, verifyAttempts: 1, verifyTimeout: .seconds(2), retryDelay: .milliseconds(1),
            reconnectInterval: .seconds(60), dropTiming: fast
        )
        account.hasDownloads = { _ in true }
        await account.start()
        #expect(account.state == .authenticated)

        let player = PlayerModel(defaults: defaults, queueFile: folder.appending(path: "queue.json"))
        let downloads = DownloadModel(root: folder.appending(path: "Downloads"), defaults: defaults, offlineCovers: OfflineCovers())
        let services = IntentServices(
            account: account, player: player, downloads: downloads, toasts: ToastCenter(), navigator: AppNavigator.shared
        )
        let recommendations = RecommendationModel(file: folder.appending(path: "recommendations.json"), defaults: defaults)
        let content = CarContentModel(services: services, recommendations: recommendations, defaults: defaults)
        let heard = Heard()
        let listening = Task { for await change in content.changes() { heard.changes.append(change) } }
        defer { listening.cancel() }
        // What the car hears as it connects is not the switch's.
        try await Task.sleep(for: .milliseconds(800))
        #expect(content.state == .ready(isOnline: true))
        heard.changes.removeAll()

        server.isUp.withLock { $0 = false }
        _ = try? await account.client?.ping()
        #expect(await Self.within(.seconds(3)) { account.state == .offlineMode })
        #expect(await Self.within(.seconds(3)) { heard.changes.contains(.library) })
        #expect(content.state == .ready(isOnline: false))
        #expect(!heard.changes.contains(.state))
    }

    private static func within(_ limit: Duration, _ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + limit
        while !condition(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(20)) }
        return condition()
    }
}

@MainActor
private final class Heard {
    var changes: [CarChange] = []
}

/// A server that answers `ping` while it's up, and can't be reached once it's down; or a gateway in front
/// of it answering every request with `gatewayStatus`.
private final class SwitchedServer: HTTPTransport, Sendable {
    let isUp = Mutex(true)
    let gatewayStatus = Mutex<Int?>(nil)

    func get(_ url: URL, timeout: TimeInterval) async throws -> (Data, HTTPURLResponse) {
        guard isUp.withLock({ $0 }) else { throw URLError(.cannotConnectToHost) }
        if let status = gatewayStatus.withLock({ $0 }) {
            return (Data("Bad Gateway".utf8), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
        let body = #"{"subsonic-response":{"status":"ok","version":"1.16.1","type":"navidrome","serverVersion":"0.64.2","openSubsonic":true}}"#
        return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}
