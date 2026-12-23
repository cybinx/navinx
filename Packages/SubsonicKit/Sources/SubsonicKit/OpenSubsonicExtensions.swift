import Foundation
import Synchronization

/// One extension an OpenSubsonic server lists (`getOpenSubsonicExtensions`, N94): its name and the versions it
/// speaks.
public struct OpenSubsonicExtension: Sendable, Hashable, Decodable {
    public var name: String
    public var versions: [Int]

    public init(name: String, versions: [Int]) {
        self.name = name
        self.versions = versions
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.lenient()
        name = c.string("name") ?? ""
        versions = c.list("versions") ?? []
    }
}

extension SubsonicClient {
    /// What each server listed, by its address, once it answered (N94): asked once per server and app run.
    private static let extensionsByServer = Mutex<[String: [OpenSubsonicExtension]]>([:])

    /// The OpenSubsonic extensions the server lists, asked once per server (by address) and kept for the app's
    /// run. A server that answers with an error (a plain Subsonic server doesn't know the call) lists none, and
    /// that is kept too; a network failure throws and isn't kept, so the next call asks again.
    public func openSubsonicExtensions() async throws -> [OpenSubsonicExtension] {
        let key = baseURL.absoluteString
        if let known = Self.extensionsByServer.withLock({ $0[key] }) { return known }
        let found: [OpenSubsonicExtension]
        do {
            found = try await get(
                "getOpenSubsonicExtensions", payload: "openSubsonicExtensions", as: [OpenSubsonicExtension].self
            ).payload ?? []
        } catch let error as SubsonicError {
            switch error {
            // The server answered, and has none to list.
            case .api, .invalidResponse, .http, .notFound: found = []
            default: throw error
            }
        }
        Self.extensionsByServer.withLock { $0[key] = found }
        return found
    }

    /// Whether the server takes `timeOffset` on a transcoded stream (OpenSubsonic's `transcodeOffset`), so a seek
    /// or a dropped connection can ask for the song from a time instead of from its start (N94).
    public func supportsTranscodeOffset() async throws -> Bool {
        try await openSubsonicExtensions().contains { $0.name == "transcodeOffset" }
    }

    /// Tests: what was kept is forgotten.
    static func forgetExtensions() {
        extensionsByServer.withLock { $0 = [:] }
    }
}
