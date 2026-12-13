import Foundation
import Testing
@testable import HubKit

/// Settings' lights (N83): the levels' light from one request the server refuses by its id alone, and the
/// session's from what the hub holds, asking nothing.
struct ServerFeatureTests {
    private static func meter(_ host: String) -> MeterClient {
        MeterClient(baseURL: URL(string: "http://\(host):4600")!, login: "u=api&t=tok&s=salt", session: StubProtocol.session)
    }

    private static func json(_ text: String) -> Data { Data(text.utf8) }

    @Test func theLevelsLightIsOnOnlyForTheServersRefusalOfTheID() async {
        let host = "light-levels-on"
        StubProtocol.register(host) { _ in
            .init(status: 422, body: Self.json(#"{"error": "That isn't a song ID.", "code": "invalid_id"}"#))
        }
        #expect(await Self.meter(host).light() == .on)
        let seen = StubProtocol.requests(host)
        #expect(seen.count == 1)
        #expect(seen.first?.method == "GET")
        #expect(seen.first?.url.path() == "/eq/" + String(repeating: "0", count: 65))
        #expect(seen.first?.headers["X-Subsonic-Login"] == "u=api&t=tok&s=salt")
    }

    @Test(arguments: [
        (302, ""), (404, "<html></html>"), (405, ""), (200, "<html>the music server's page</html>"),
        (422, #"{"error": "x", "code": "analysis"}"#), (401, ""),
    ])
    func theMusicServersOwnAnswerIsGrey(status: Int, body: String) async {
        let host = "light-levels-off-\(status)-\(body.count)"
        StubProtocol.register(host) { _ in .init(status: status, body: Self.json(body), headers: ["Location": "/app/"]) }
        #expect(await Self.meter(host).light() == .off)
    }

    @Test func noAnswerOrAServerErrorIsUnknown() async {
        StubProtocol.register("light-levels-down") { _ in .init(status: 0, body: Data(), fails: true) }
        #expect(await Self.meter("light-levels-down").light() == .unknown)
        StubProtocol.register("light-levels-busy") { _ in .init(status: 503, body: Data()) }
        #expect(await Self.meter("light-levels-busy").light() == .unknown)
    }

    // MARK: The session

    private static func account(_ host: String) -> HubAccount {
        HubAccount(baseURL: URL(string: "http://\(host):4600")!, username: "api", login: "u=api&t=tok&s=salt", loginDigest: Data("d".utf8))
    }

    private static func sessions() -> HubSessions {
        HubSessions(session: StubProtocol.session, now: { Date(timeIntervalSince1970: 1_794_268_800) }, random: { Data(count: $0) })
    }

    /// A server with sessions (`hello` and `session` answered), or without (`hello` refused as an unknown path).
    private static func serve(_ host: String, sessions: Bool) {
        StubProtocol.register(host) { seen in
            let path = seen.url.path()
            if path.hasSuffix("/eq/hello") {
                guard sessions else { return .init(status: 302, body: Data(), headers: ["Location": "/app/"]) }
                let challenge = Data(repeating: 7, count: 32).base64EncodedString()
                return .init(status: 200, body: json(#"{"v":1,"challenge":"\#(challenge)","expects":"none","now":1794268800}"#))
            }
            if path.hasSuffix("/eq/session") {
                let secret = Data(repeating: 1, count: 32).base64EncodedString()
                return .init(status: 200, body: json(#"{"v":1,"session":"s1","secret":"\#(secret)","expires":604800}"#))
            }
            return .init(status: 422, body: json(#"{"error": "That isn't a song ID.", "code": "invalid_id"}"#))
        }
    }

    @Test func theSessionLightAsksNothing() async {
        let host = "light-session-fresh"
        Self.serve(host, sessions: true)
        #expect(await Self.sessions().standing(for: Self.account(host)) == .unknown)
        #expect(StubProtocol.requests(host).isEmpty, "the light never signs in")
    }

    @Test func aSessionHeldIsOnAndTheOldWayIsGrey() async {
        let on = "light-session-on"
        Self.serve(on, sessions: true)
        let sessions = Self.sessions()
        #expect(await MeterClient(account: Self.account(on), sessions: sessions).light() == .on)
        let asked = StubProtocol.requests(on).count
        #expect(await sessions.standing(for: Self.account(on)) == .on)
        #expect(StubProtocol.requests(on).count == asked)

        let off = "light-session-off"
        Self.serve(off, sessions: false)
        let plain = Self.sessions()
        _ = await MeterClient(account: Self.account(off), sessions: plain).light()
        #expect(await plain.standing(for: Self.account(off)) == .off)
    }
}
