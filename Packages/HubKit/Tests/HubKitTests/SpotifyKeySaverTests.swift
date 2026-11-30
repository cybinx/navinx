import Foundation
import Testing
@testable import HubKit

/// Settings' Admin tab setting the server's Spotify key (D274): the server's save action, then the key
/// asked again.
struct SpotifyKeySaverTests {
    private static let id = "0123456789abcdef0123456789abcdef"

    private func saver(_ host: String) -> SpotifyKeySaver {
        let base = URL(string: "http://\(host):4600/music")!
        let login = "u=api&t=tok&s=salt"
        return SpotifyKeySaver(
            actions: HubClient(baseURL: base, login: login, session: StubProtocol.session),
            keys: SpotifyKeyClient(baseURL: base, login: login, session: StubProtocol.session, timeout: 2)
        )
    }

    /// The save's answer, and what `GET /eq/import` gives afterwards.
    private func serve(_ host: String, save: Int, key: String?) {
        StubProtocol.register(host) { seen in
            if seen.method == "POST" {
                return .init(status: save, body: Data(#"{"present":"none","toast":"Saved."}"#.utf8))
            }
            guard let key else { return .init(status: 404, body: Data("404 page not found".utf8)) }
            return .init(status: 200, body: Data(#"{"v":1,"spotify":{"client_id":"\#(key)"}}"#.utf8))
        }
    }

    @Test func savesWithTheServersActionAndChecksTheKey() async throws {
        serve("save-ok", save: 200, key: Self.id)
        #expect(await saver("save-ok").save("  0123456789ABCDEF0123456789abcdef\n") == .saved(clientID: Self.id))
        let seen = StubProtocol.requests("save-ok")
        #expect(seen.map(\.method) == ["POST", "GET"])
        #expect(seen[0].url.absoluteString == "http://save-ok:4600/music/panel")
        #expect(seen[0].headers["X-Subsonic-Login"] == "u=api&t=tok&s=salt")
        let body = try #require(seen[0].body)
        let sent = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(sent["screen"] as? String == "spotify")
        #expect(sent["action"] as? String == "save")
        #expect(sent["values"] as? [String: String] == ["clientId": Self.id])
        #expect(seen[1].url.absoluteString == "http://save-ok:4600/music/eq/import")
    }

    @Test func aWrongIDSendsNothing() async {
        serve("save-bad", save: 200, key: Self.id)
        #expect(await saver("save-bad").save("0123456789abcdef") == .notAClientID)
        #expect(await saver("save-bad").save("0123456789abcdef0123456789abcdeg") == .notAClientID)
        #expect(StubProtocol.requests("save-bad").isEmpty)
    }

    @Test(arguments: [
        // Refused (not an administrator the server takes, or no such screen): the server's own 405.
        (405, String?.some(id), SpotifyKeySaver.Outcome.refused),
        (302, String?.some(id), .refused),
        // Taken, but the server gives out another key, or none.
        (200, String?.some("ffffffffffffffffffffffffffffffff"), .refused),
        (200, String?.none, .refused),
        (502, String?.some(id), .unreachable),
        (429, String?.some(id), .unreachable),
    ])
    func otherAnswers(_ answer: (Int, String?, SpotifyKeySaver.Outcome)) async {
        let host = "save-\(answer.0)-\(answer.1?.prefix(4) ?? "none")"
        serve(host, save: answer.0, key: answer.1)
        #expect(await saver(host).save(Self.id) == answer.2)
    }

    @Test func noAnswerIsUnreachable() async {
        StubProtocol.register("save-down") { _ in .init(status: 0, body: Data(), fails: true) }
        #expect(await saver("save-down").save(Self.id) == .unreachable)
    }

    @Test func showsOnlyTheLastFour() {
        #expect(SpotifyKeySaver.masked(Self.id) == "•••• cdef")
        #expect(!SpotifyKeySaver.masked(Self.id).contains("0123"))
    }
}
