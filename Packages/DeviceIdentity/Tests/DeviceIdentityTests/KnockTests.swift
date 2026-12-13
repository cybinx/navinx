import CryptoKit
import Foundation
import Synchronization
import Testing
@testable import DeviceIdentity

/// C111: the knock. Its datagram against the gateway front's vectors (`knock_vectors.json`, made by
/// `Server/gateway/h3front`'s Go tests), its rotation, when the knocker knocks, the descriptor, and that a
/// plain server (no device certificate) gets nothing new. The end-to-end run against a local front is
/// `KnockLocalRun`, off unless `KNOCK_E2E_DIR` is set.
struct KnockVectors: Decodable {
    let gateway_private: String
    let gateway_public: String
    let ephemeral_private: String
    let device_private: String
    let device_spki: String
    let device_who: String
    let time: Int64
    let device_datagram: String
    let code: String
    let username: String
    let invite_key: String
    let invite_who: String
    let invite_datagram: String

    static func load() throws -> KnockVectors {
        let url = try #require(Bundle.module.url(forResource: "knock_vectors", withExtension: "json", subdirectory: "Fixtures"))
        return try JSONDecoder().decode(KnockVectors.self, from: Data(contentsOf: url))
    }
}

func unhex(_ text: String) -> Data {
    var data = Data()
    var index = text.startIndex
    while index < text.endIndex {
        let next = text.index(index, offsetBy: 2)
        data.append(UInt8(text[index..<next], radix: 16)!)
        index = next
    }
    return data
}

func hexOf(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }

/// The gateway's side, written here with CryptoKit for the tests: opens a datagram, returns its body.
func openKnock(_ datagram: Data, gatewayPrivate: Data) throws -> Data {
    #expect(datagram.count == 131 && datagram.first == 0x01)
    let key = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: gatewayPrivate)
    let e = datagram.subdata(in: 1..<33)
    let shared = try key.sharedSecretFromKeyAgreement(with: Curve25519.KeyAgreement.PublicKey(rawRepresentation: e))
    let symmetric = shared.hkdfDerivedSymmetricKey(
        using: SHA256.self, salt: e + key.publicKey.rawRepresentation, sharedInfo: Data("navinx-knock-v1".utf8), outputByteCount: 32
    )
    let box = try ChaChaPoly.SealedBox(
        nonce: ChaChaPoly.Nonce(data: Data(count: 12)), ciphertext: datagram.subdata(in: 33..<115), tag: datagram.subdata(in: 115..<131)
    )
    return try ChaChaPoly.open(box, using: symmetric, authenticating: datagram.prefix(33))
}

/// Whether a device datagram's body verifies with `publicKey`.
func verifiesDevice(_ datagram: Data, body: Data, gatewayPublic: Data, publicKey: P256.Signing.PublicKey) -> Bool {
    let message = Data("navinx-knock-v1\n".utf8) + gatewayPublic + datagram.subdata(in: 1..<33) + body.prefix(18)
    guard let signature = try? P256.Signing.ECDSASignature(rawRepresentation: body.suffix(64)) else { return false }
    return publicKey.isValidSignature(signature, for: message)
}

@Suite struct KnockDatagramTests {
    @Test func theInviteDatagramIsTheVectorsByteForByte() throws {
        let v = try KnockVectors.load()
        let ki = KnockDatagram.inviteKey(code: v.code, username: v.username)
        #expect(hexOf(ki) == v.invite_key)
        #expect(hexOf(KnockDatagram.inviteWho(ki)) == v.invite_who)
        let datagram = try KnockDatagram.invite(
            gatewayKey: unhex(v.gateway_public), inviteKey: ki, time: v.time,
            ephemeral: Curve25519.KeyAgreement.PrivateKey(rawRepresentation: unhex(v.ephemeral_private))
        )
        #expect(hexOf(datagram) == v.invite_datagram)
    }

    @Test func theGatewaysDeviceDatagramOpensAndVerifies() throws {
        let v = try KnockVectors.load()
        let device = try P256.Signing.PrivateKey(rawRepresentation: unhex(v.device_private))
        #expect(device.publicKey.derRepresentation.base64EncodedString() == v.device_spki)
        let datagram = unhex(v.device_datagram)
        let body = try openKnock(datagram, gatewayPrivate: unhex(v.gateway_private))
        #expect(body.prefix(2) == Data([0x01, 0x00]))
        #expect(hexOf(body.subdata(in: 10..<18)) == v.device_who)
        #expect(verifiesDevice(datagram, body: body, gatewayPublic: unhex(v.gateway_public), publicKey: device.publicKey))
    }

    @Test func oursOpensVerifiesAndNeverRepeats() throws {
        let v = try KnockVectors.load()
        let key = SoftwareDeviceKey(try P256.Signing.PrivateKey(rawRepresentation: unhex(v.device_private)))
        let gateway = unhex(v.gateway_public)
        let first = try KnockDatagram.device(gatewayKey: gateway, spki: key.subjectPublicKeyInfo, time: v.time, sign: key.sign)
        let second = try KnockDatagram.device(gatewayKey: gateway, spki: key.subjectPublicKeyInfo, time: v.time, sign: key.sign)
        #expect(first.count == 131 && second.count == 131)
        #expect(first.subdata(in: 1..<33) != second.subdata(in: 1..<33)) // a one-time key each: no two alike
        for datagram in [first, second] {
            let body = try openKnock(datagram, gatewayPrivate: unhex(v.gateway_private))
            #expect(hexOf(body.subdata(in: 10..<18)) == v.device_who)
            #expect(body.subdata(in: 2..<10) == withUnsafeBytes(of: UInt64(v.time).bigEndian) { Data($0) })
            #expect(verifiesDevice(datagram, body: body, gatewayPublic: gateway, publicKey: key.privateKey.publicKey))
        }
        // Sealed to another gateway, it doesn't open with this one's key.
        let other = try KnockDatagram.device(
            gatewayKey: Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation, spki: key.subjectPublicKeyInfo, time: v.time, sign: key.sign
        )
        #expect(throws: (any Error).self) { try openKnock(other, gatewayPrivate: unhex(v.gateway_private)) }
    }

    @Test func theDescriptorField() {
        let key = Data(repeating: 7, count: 32)
        let good: [String: Any] = ["v": 1, "ports": [443], "key": key.base64EncodedString()]
        #expect(KnockDescriptor(field: good) == KnockDescriptor(ports: [443], key: key))
        for bad: Any? in [nil, "x", ["v": 2, "ports": [443], "key": key.base64EncodedString()],
                          ["v": 1, "ports": [], "key": key.base64EncodedString()], ["v": 1, "ports": [70000], "key": key.base64EncodedString()],
                          ["v": 1, "ports": [443], "key": Data(count: 31).base64EncodedString()], ["v": 1, "ports": [443]]] {
            #expect(KnockDescriptor(field: bad) == nil)
        }
        let store = KnockDescriptors(defaults: UserDefaults(suiteName: "c111-\(UUID())")!)
        let origin = DeviceOrigin(host: "music.example", port: 443)
        #expect(store.isDue(origin))
        store.learn(from: ["v": 1, "knock": good], origin: origin, offset: 3, now: Date(timeIntervalSince1970: 1000))
        #expect(store.descriptor(for: origin) == KnockDescriptor(ports: [443], key: key))
        #expect(store.entry(for: origin)?.offset == 3)
        #expect(!store.isDue(origin, now: Date(timeIntervalSince1970: 1000 + 3600)))
        #expect(store.isDue(origin, now: Date(timeIntervalSince1970: 1000 + KnockDescriptors.askEvery)))
        store.learn(from: ["v": 1], origin: origin, offset: 0) // an answer without the field: forgotten
        #expect(store.descriptor(for: origin) == nil)
        #expect(!store.isDue(origin))
    }
}

/// A sender that sends nothing and keeps what it was given.
final class RecordingSender: KnockSending, @unchecked Sendable {
    let lock = NSLock()
    var sent: [(Data, KnockAddress)] = []
    var cached: [KnockAddress]?
    var lookUps = 0
    let addresses = [KnockAddress(family: AF_INET, bytes: Data([1])), KnockAddress(family: AF_INET6, bytes: Data([2]))]

    init(cached: Bool = true) {
        self.cached = cached ? addresses : nil
    }

    func cachedAddresses(host: String, port: Int) -> [KnockAddress]? { lock.withLock { cached } }
    func resolve(host: String, port: Int) async -> [KnockAddress] {
        lock.withLock {
            lookUps += 1
            cached = addresses
            return addresses
        }
    }
    func send(_ datagram: Data, to address: KnockAddress) { lock.withLock { sent.append((datagram, address)) } }
    var count: Int { lock.withLock { sent.count } }
}

final class TestClock: @unchecked Sendable {
    let lock = NSLock()
    var now = Date(timeIntervalSince1970: 1_764_400_000)
    func advance(_ seconds: TimeInterval) { lock.withLock { now += seconds } }
    func read() -> Date { lock.withLock { now } }
}

@Suite(.serialized) struct KnockerTests {
    let main = URL(string: "https://music.example/rest/ping")!
    let gateway = Curve25519.KeyAgreement.PrivateKey()

    /// A signed-in profile with (or without) a record at the main address and a device key, a knocker with a
    /// recording sender and a test clock, and (or not) the add-on's descriptor.
    func setUp(enrolled: Bool = true, descriptor: Bool = true, cached: Bool = true)
        -> (DeviceCertificates, RecordingSender, TestClock, MemoryKeys, UUID)
    {
        let defaults = UserDefaults(suiteName: "c111-\(UUID())")!
        let records = DeviceRecords(defaults: defaults)
        let knocks = KnockDescriptors(defaults: defaults)
        let profile = UUID()
        let keys = MemoryKeys()
        keys.keys[profile] = SoftwareDeviceKey()
        let origin = DeviceOrigin(main)!
        if enrolled { records.set(DeviceRecords.Record(origin: origin.text), for: profile) }
        if descriptor {
            knocks.learn(from: ["knock": ["v": 1, "ports": [443], "key": gateway.publicKey.rawRepresentation.base64EncodedString()]],
                         origin: origin, offset: 0)
        }
        let sender = RecordingSender(cached: cached)
        let clock = TestClock()
        let certificates = DeviceCertificates(
            store: keys, records: records, http3Switch: { true },
            knocker: Knocker(descriptors: knocks, sender: sender, now: { clock.read() })
        )
        certificates.use(profile: profile, server: URL(string: "https://music.example")!)
        return (certificates, sender, clock, keys, profile)
    }

    @Test func knocksBeforeASessionsFirstRequestOnly() async throws {
        let (certificates, sender, clock, keys, profile) = setUp()
        let session = URLSession(configuration: .ephemeral)
        await certificates.knock(before: main, on: session)
        // One datagram of its own for each address family, sent twice (the same bytes).
        #expect(sender.count == 4)
        let datagrams = sender.sent.map(\.0)
        #expect(datagrams[0] == datagrams[1] && datagrams[2] == datagrams[3] && datagrams[0] != datagrams[2])
        #expect(Set(sender.sent.map(\.1)) == Set(sender.addresses))
        // It opens with the gateway's key and verifies with the profile's device key.
        let body = try openKnock(datagrams[0], gatewayPrivate: gateway.rawRepresentation)
        let key = try #require(keys.keys[profile])
        #expect(verifiesDevice(datagrams[0], body: body, gatewayPublic: gateway.publicKey.rawRepresentation, publicKey: key.privateKey.publicKey))
        // The same session again soon: nothing. Another session within `sharedFor`: nothing (that knock covers it).
        clock.advance(10)
        await certificates.knock(before: main, on: session)
        let other = URLSession(configuration: .ephemeral)
        clock.advance(-9)
        await certificates.knock(before: main, on: other)
        #expect(sender.count == 4)
        // A new session later: a knock. The first one after an idle gap: a knock.
        clock.advance(Knocker.sharedFor + 10)
        await certificates.knock(before: main, on: URLSession(configuration: .ephemeral))
        #expect(sender.count == 8)
        clock.advance(Knocker.idleGap + 1)
        await certificates.knock(before: main, on: session)
        #expect(sender.count == 12)
    }

    @Test func nothingForAPlainServerAnotherHostOrWithoutADescriptor() async {
        let session = URLSession(configuration: .ephemeral)
        // Not enrolled (a plain Navidrome server): no HTTP/3, so no knock, and nothing looked up.
        let (plain, plainSender, _, _, _) = setUp(enrolled: false)
        await plain.knock(before: main, on: session)
        plain.knockSoon(before: main, on: session)
        #expect(plainSender.count == 0 && plainSender.lookUps == 0)
        // Enrolled, but another host, plain http, the home-network address, or no descriptor from the add-on.
        let (certificates, sender, _, _, _) = setUp()
        for url in ["https://other.example/rest/ping", "http://music.example/rest/ping", "https://music.example:8443/rest/ping", "http://192.168.1.5:4533/rest/ping"] {
            await certificates.knock(before: URL(string: url)!, on: session)
        }
        #expect(sender.count == 0)
        let (silent, silentSender, _, _, _) = setUp(descriptor: false)
        await silent.knock(before: main, on: session)
        #expect(silentSender.count == 0 && silentSender.lookUps == 0)
    }

    /// The feed can't wait: without a cached address nothing is sent, the look-up made for next time.
    @Test func theFeedsKnockNeverWaits() async throws {
        let (certificates, sender, clock, _, _) = setUp(cached: false)
        let session = URLSession(configuration: .ephemeral)
        certificates.knockSoon(before: main, on: session)
        #expect(sender.count == 0)
        try await Task.sleep(for: .milliseconds(200))
        #expect(sender.lookUps == 1)
        clock.advance(Knocker.idleGap + 1)
        certificates.knockSoon(before: main, on: session)
        #expect(sender.count == 4)
    }
}
