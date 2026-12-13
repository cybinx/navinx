import CryptoKit
import Foundation
import Synchronization
import Testing
@testable import DeviceIdentity

/// C111's end-to-end run: Apple's stack in the simulator against the gateway's own front on this Mac
/// (`Server/gateway/h3front`'s `TestServeForTheApp`, in **enforce**), through the app's own path
/// (`DeviceCertificates.data(for:on:)`: HTTP/3 marked, the knock, the request). Off unless
/// `TEST_RUNNER_KNOCK_E2E_DIR` names the folder the front wrote `run.json` to (its CA added to the
/// simulator first). Expected: the session's first request knocks and goes over HTTP/3; its next one, on a
/// new connection after the front's 3 s idle timeout, rides on the front's token with no knock; a session
/// with no descriptor (nothing knocks), once the first knock's opening has ended, is dropped over QUIC and
/// goes on over HTTP/2, as today.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["KNOCK_E2E_DIR"] != nil))
struct KnockLocalRun {
    struct Run: Decodable {
        let port: Int
        let knock_public: String
        let device_private: String
    }

    final class Protocols: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        let lock = NSLock()
        var seen: [String] = []
        func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
            let name = metrics.transactionMetrics.last?.networkProtocolName ?? "?"
            lock.withLock { seen.append(name) }
        }
        var all: [String] { lock.withLock { seen } }
    }

    final class CountingSender: KnockSending, @unchecked Sendable {
        let real = UDPKnockSender()
        let lock = NSLock()
        var count = 0
        func cachedAddresses(host: String, port: Int) -> [KnockAddress]? { real.cachedAddresses(host: host, port: port) }
        func resolve(host: String, port: Int) async -> [KnockAddress] { await real.resolve(host: host, port: port) }
        func send(_ datagram: Data, to address: KnockAddress) {
            lock.withLock { count += 1 }
            real.send(datagram, to: address)
        }
        var sent: Int { lock.withLock { count } }
    }

    @Test func knockTokenHTTP3ThenHTTP2WithoutAKnock() async throws {
        let dir = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["KNOCK_E2E_DIR"]))
        let run = try JSONDecoder().decode(Run.self, from: Data(contentsOf: dir.appending(path: "run.json")))
        let server = URL(string: "https://localhost:\(run.port)")!
        let origin = try #require(DeviceOrigin(server))
        let defaults = UserDefaults(suiteName: "c111-e2e-\(UUID())")!
        let records = DeviceRecords(defaults: defaults)
        let knocks = KnockDescriptors(defaults: defaults)
        let profile = UUID()
        let keys = MemoryKeys()
        keys.keys[profile] = SoftwareDeviceKey(try P256.Signing.PrivateKey(rawRepresentation: unhex(run.device_private)))
        records.set(DeviceRecords.Record(origin: origin.text), for: profile)
        knocks.learn(from: ["knock": ["v": 1, "ports": [run.port], "key": run.knock_public]], origin: origin, offset: 0)
        let sender = CountingSender()
        let certificates = DeviceCertificates(store: keys, records: records, http3Switch: { true },
                                              knocker: Knocker(descriptors: knocks, sender: sender))
        certificates.use(profile: profile, server: server)

        let protocols = Protocols()
        let session = URLSession(configuration: .ephemeral, delegate: protocols, delegateQueue: nil)
        let request = URLRequest(url: server.appending(path: "eq/enroll/hello"), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)

        let began = Date()
        _ = try await certificates.data(for: request, on: session)
        print("C111| first request in \(Int(Date().timeIntervalSince(began) * 1000)) ms, knocks sent \(sender.sent)")
        #expect(sender.sent >= 2) // one datagram per address family, twice each
        let knocked = sender.sent
        try await Task.sleep(for: .seconds(4)) // past the front's idle timeout: the next request needs a new connection
        _ = try await certificates.data(for: request, on: session)
        #expect(sender.sent == knocked) // the same session, within the idle gap: no knock, the token does it
        try await Task.sleep(for: .milliseconds(300))
        #expect(protocols.all == ["h3", "h3"])
        print("C111| protocols \(protocols.all)")

        // No descriptor (a server that doesn't advertise the knock, or a knock that got nowhere): the front in
        // enforce drops the tokenless first packet and the system goes on over HTTP/2.
        knocks.forget(origin)
        try await Task.sleep(for: .seconds(16)) // the first knock's opening (15 s) has ended
        let fallback = Protocols()
        let plain = URLSession(configuration: .ephemeral, delegate: fallback, delegateQueue: nil)
        let start = Date()
        _ = try await certificates.data(for: request, on: plain)
        try await Task.sleep(for: .milliseconds(300))
        print("C111| without a knock: \(fallback.all) in \(Int(Date().timeIntervalSince(start) * 1000)) ms")
        #expect(fallback.all == ["h2"])
        #expect(sender.sent == knocked)
        try Data().write(to: dir.appending(path: "stop"))
    }
}
