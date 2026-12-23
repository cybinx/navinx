import Foundation
import Testing
@testable import SubsonicKit

/// N94: `getOpenSubsonicExtensions`, asked once per server. Each test uses an address of its own, as what a
/// server listed is kept for the app's run.
@Suite struct OpenSubsonicExtensionsTests {
    private func client(_ host: String, _ reply: Reply) throws -> (SubsonicClient, FakeTransport) {
        try makeClient(["getOpenSubsonicExtensions": reply], config: ServerConfig(serverURL: host, username: "demo", password: "demo"))
    }

    @Test func navidromesListIsReadAndAskedOnce() async throws {
        let (client, transport) = try client("ext-one.example.com", .fixture("getOpenSubsonicExtensions"))
        let found = try await client.openSubsonicExtensions()
        #expect(found.count == 7)
        #expect(found.first == OpenSubsonicExtension(name: "transcodeOffset", versions: [1]))
        #expect(found.contains(OpenSubsonicExtension(name: "songLyrics", versions: [1, 2])))
        #expect(try await client.supportsTranscodeOffset())
        #expect(transport.requests.count == 1)
    }

    @Test func aPlainSubsonicServerListsNoneAndThatIsKept() async throws {
        let failed = #"{"subsonic-response":{"status":"failed","version":"1.16.1","error":{"code":0,"message":"Unknown method"}}}"#
        let (client, transport) = try client("ext-two.example.com", .body(failed))
        #expect(try await client.openSubsonicExtensions().isEmpty)
        #expect(try await !client.supportsTranscodeOffset())
        #expect(transport.requests.count == 1)
    }

    @Test func aNetworkFailureIsNotKept() async throws {
        let (client, transport) = try client("ext-three.example.com", .failure(.notConnectedToInternet))
        await #expect(throws: SubsonicError.self) { try await client.openSubsonicExtensions() }
        await #expect(throws: SubsonicError.self) { try await client.openSubsonicExtensions() }
        #expect(transport.requests.count == 2)
    }
}
