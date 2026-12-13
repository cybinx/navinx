import CommonCrypto
import CryptoKit
import Darwin
import dnssd
import Foundation
import Synchronization

// The knock (C111; C69's "The knock, v1"; D285, D287): one UDP datagram before a session's first HTTP/3
// connection to a device-certificate server, so the gateway's first-packet filter lets that connection in
// without a token (iOS keeps the gateway's tokens only within one URLSession, C108). Each datagram is new:
// sealed to the gateway's key with a one-time key of its own, signed inside by the device's key, stamped
// with the time; the gateway accepts each one once, within ±2 minutes. Nothing answers a knock, and
// nothing waits for one: a knock that gets nowhere costs the connection its HTTP/3, and the system goes on
// over HTTP/2 as before (C108: about 0.12 s). The gateway's front (`Server/gateway/h3front/knock.go`)
// holds the format; its vectors are this package's `Fixtures/knock_vectors.json`.

/// Where and how a server takes knocks: the add-on's `knock` field (`hello`, `status`, `renew`).
public struct KnockDescriptor: Codable, Equatable, Sendable {
    /// The UDP ports at the main address's host.
    public var ports: [Int]
    /// The gateway's X25519 public key.
    public var key: Data

    public init(ports: [Int], key: Data) {
        self.ports = ports
        self.key = key
    }

    /// The field as the add-on sends it (`{"v": 1, "ports": [443], "key": "<base64>"}`); nil for anything
    /// else (another version, no key, a port that isn't one).
    public init?(field: Any?) {
        guard let field = field as? [String: Any], field["v"] as? Int == 1,
              let key = (field["key"] as? String).flatMap({ Data(base64Encoded: $0) }), key.count == 32,
              let ports = field["ports"] as? [Int], !ports.isEmpty, ports.count <= 4,
              ports.allSatisfy({ (1...65535).contains($0) }) else { return nil }
        self.init(ports: ports, key: key)
    }

    /// The DNS record (N79; C69's format): `v=1 ports=<p>[,<p>] key=<base64>`, fields in any order,
    /// others (`every=`) ignored; nil for anything else.
    public init?(txt: String) {
        var fields: [String: String] = [:]
        for part in txt.split(whereSeparator: \.isWhitespace) {
            let pair = part.split(separator: "=", maxSplits: 1)
            guard pair.count == 2 else { continue }
            fields[String(pair[0]).lowercased()] = String(pair[1])
        }
        let ports = (fields["ports"] ?? "").split(separator: ",").compactMap { Int($0) }
        guard fields["v"] == "1", let key = fields["key"].flatMap({ Data(base64Encoded: $0) }), key.count == 32,
              !ports.isEmpty, ports.count <= 4, ports.allSatisfy({ (1...65535).contains($0) }) else { return nil }
        self.init(ports: ports, key: key)
    }

    /// The TXT record's name for a server's host: `_navinx-knock._udp.<host>`.
    public static func recordName(for host: String) -> String { "_navinx-knock._udp." + host.lowercased() }

    private enum CodingKeys: String, CodingKey {
        case ports = "ports"
        case key = "key"
    }
}

/// Finds a server's knock in DNS (N79): read only when the main address gave no answer at all and the app
/// holds no descriptor there. `DNSKnockLookup` is the real one; tests a stand-in.
public protocol KnockLookup: Sendable {
    func descriptor(for host: String) async -> KnockDescriptor?
}

/// The TXT record through the system's resolver (`dnssd`), at most `timeout`.
public struct DNSKnockLookup: KnockLookup {
    public static let timeout: TimeInterval = 3

    public init() {}

    public func descriptor(for host: String) async -> KnockDescriptor? {
        let texts = await TXTQuery.run(name: KnockDescriptor.recordName(for: host), timeout: Self.timeout)
        return texts.lazy.compactMap(KnockDescriptor.init(txt:)).first
    }
}

/// One TXT query: everything on its own serial queue (the callback, the timeout, the end).
final class TXTQuery: @unchecked Sendable {
    private let queue = DispatchQueue(label: "navinx.knock.txt")
    private var ref: DNSServiceRef?
    private var texts: [String] = []
    private var done: CheckedContinuation<[String], Never>?

    static func run(name: String, timeout: TimeInterval) async -> [String] {
        let query = TXTQuery()
        return await withCheckedContinuation { done in
            query.queue.async { query.start(name: name, timeout: timeout, done: done) }
        }
    }

    private func start(name: String, timeout: TimeInterval, done: CheckedContinuation<[String], Never>) {
        self.done = done
        let context = Unmanaged.passRetained(self).toOpaque()
        var made: DNSServiceRef?
        let error = DNSServiceQueryRecord(
            &made, DNSServiceFlags(kDNSServiceFlagsReturnIntermediates), 0, name,
            UInt16(kDNSServiceType_TXT), UInt16(kDNSServiceClass_IN), TXTQuery.reply, context
        )
        guard error == kDNSServiceErr_NoError, let made else {
            Unmanaged<TXTQuery>.fromOpaque(context).release()
            finish()
            return
        }
        ref = made
        DNSServiceSetDispatchQueue(made, queue)
        queue.asyncAfter(deadline: .now() + timeout) { [self] in finish() }
    }

    private static let reply: DNSServiceQueryRecordReply = { _, flags, _, error, _, _, _, length, data, _, context in
        guard let context else { return }
        let query = Unmanaged<TXTQuery>.fromOpaque(context).takeUnretainedValue()
        if error == kDNSServiceErr_NoError, flags & DNSServiceFlags(kDNSServiceFlagsAdd) != 0, let data {
            query.texts.append(TXTQuery.text(Data(bytes: data, count: Int(length))))
        }
        if error != kDNSServiceErr_NoError || flags & DNSServiceFlags(kDNSServiceFlagsMoreComing) == 0 {
            query.finish()
        }
    }

    /// A TXT record's character-strings (each one length byte and its bytes), joined with spaces.
    static func text(_ rdata: Data) -> String {
        let bytes = [UInt8](rdata)
        var parts: [String] = []
        var index = 0
        while index < bytes.count {
            let count = Int(bytes[index])
            index += 1
            guard index + count <= bytes.count else { break }
            parts.append(String(decoding: bytes[index..<index + count], as: UTF8.self))
            index += count
        }
        return parts.joined(separator: " ")
    }

    private func finish() {
        guard let done else { return }
        self.done = nil
        if let ref {
            DNSServiceRefDeallocate(ref)
            self.ref = nil
            Unmanaged.passUnretained(self).release() // the reference the query held
        }
        done.resume(returning: texts)
    }
}

/// What the app knows of each server's knock, by main address (`DeviceOrigin.text`): the descriptor the add-on
/// last gave (none: the server takes no knock), the clock correction from that answer, and when it was last
/// asked. Nothing here is secret (a public key and ports), so it's settings, under a key no earlier build
/// wrote, apart from the device records (which an approval replaces whole).
public struct KnockDescriptors: @unchecked Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        public var descriptor: KnockDescriptor?
        /// The server's clock minus the phone's (seconds), as `EnrollClient` took it from the answer's `Date`.
        public var offset: Double
        /// When an answer last said (unix seconds).
        public var checked: Double

        private enum CodingKeys: String, CodingKey {
            case descriptor = "descriptor"
            case offset = "offset"
            case checked = "checked"
        }
    }

    public static let shared = KnockDescriptors()
    static let key = "device_knocks"
    /// How often an approved phone asks `hello` for the knock when nothing else has told it (`isDue`).
    public static let askEvery: TimeInterval = 24 * 3600

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func entry(for origin: DeviceOrigin) -> Entry? { all()[origin.text] }

    public func descriptor(for origin: DeviceOrigin) -> KnockDescriptor? { entry(for: origin)?.descriptor }

    /// An answer of the add-on's from `origin`: its `knock` field kept, or, without one, any kept forgotten.
    public func learn(from answer: [String: Any], origin: DeviceOrigin, offset: TimeInterval, now: Date = Date()) {
        var list = all()
        list[origin.text] = Entry(descriptor: KnockDescriptor(field: answer["knock"]), offset: offset, checked: now.timeIntervalSince1970)
        save(list)
    }

    /// A descriptor from DNS (N79), for an address no answer of the add-on's has spoken for: kept until the
    /// add-on's next answer there replaces it, and the daily `hello` stays due. True when it's new or changed.
    @discardableResult
    public func learn(fromDNS descriptor: KnockDescriptor, origin: DeviceOrigin) -> Bool {
        var list = all()
        let kept = list[origin.text]
        guard kept?.descriptor != descriptor else { return false }
        list[origin.text] = Entry(descriptor: descriptor, offset: kept?.offset ?? 0, checked: 0)
        save(list)
        return true
    }

    /// Whether no answer from `origin` has said anything about the knock for `askEvery`.
    public func isDue(_ origin: DeviceOrigin, now: Date = Date()) -> Bool {
        guard let entry = entry(for: origin) else { return true }
        return now.timeIntervalSince1970 - entry.checked >= Self.askEvery
    }

    public func forget(_ origin: DeviceOrigin) {
        var list = all()
        guard list.removeValue(forKey: origin.text) != nil else { return }
        save(list)
    }

    private func all() -> [String: Entry] {
        guard let data = defaults.data(forKey: Self.key),
              let list = try? JSONDecoder().decode([String: Entry].self, from: data) else { return [:] }
        return list
    }

    private func save(_ list: [String: Entry]) {
        defaults.set(try? JSONEncoder().encode(list), forKey: Self.key)
    }
}

/// The datagram (131 bytes; the layout is `knock.go`'s).
public enum KnockDatagram {
    static let size = 131
    static let version: UInt8 = 0x01
    static let kindDevice: UInt8 = 0x01
    static let kindInvite: UInt8 = 0x02
    static let info = Data("navinx-knock-v1".utf8)
    static let messagePrefix = Data("navinx-knock-v1\n".utf8)
    static let inviteIDPrefix = Data("navinx-knock-invite-id-v1\n".utf8)
    static let inviteSaltPrefix = Data("navinx-knock-invite-v1\n".utf8)
    static let inviteRounds: UInt32 = 600_000

    enum Failure: Error { case key, seal }

    /// SHA-256 of the device key's SubjectPublicKeyInfo, its first 8 bytes.
    static func deviceWho(_ spki: Data) -> Data { Data(SHA256.hash(data: spki).prefix(8)) }

    /// Ki's own name, the first 8 bytes of SHA-256("navinx-knock-invite-id-v1\n" || Ki).
    static func inviteWho(_ ki: Data) -> Data { Data(SHA256.hash(data: inviteIDPrefix + ki).prefix(8)) }

    /// Ki (D233): from the invite's code (8 characters, as `request` sends it) and the username, as the add-on
    /// works it out at `invite`.
    public static func inviteKey(code: String, username: String) -> Data {
        let password = Array(code.utf8)
        let salt = Array(inviteSaltPrefix + Data(username.lowercased().utf8))
        var out = [UInt8](repeating: 0, count: 32)
        let status = password.withUnsafeBufferPointer { p in
            CCKeyDerivationPBKDF(
                CCPBKDFAlgorithm(kCCPBKDF2), p.baseAddress.map { UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self) }, p.count,
                salt, salt.count, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), inviteRounds, &out, out.count
            )
        }
        return status == kCCSuccess ? Data(out) : Data()
    }

    /// A device's knock: `sign` is the device key's (X9.62 DER over SHA-256 of the message).
    public static func device(
        gatewayKey: Data, spki: Data, time: Int64, sign: (Data) throws -> Data,
        ephemeral: Curve25519.KeyAgreement.PrivateKey = .init()
    ) throws -> Data {
        try seal(gatewayKey: gatewayKey, ephemeral: ephemeral, kind: kindDevice, time: time, who: deviceWho(spki)) { message in
            try P256.Signing.ECDSASignature(derRepresentation: sign(message)).rawRepresentation
        }
    }

    /// An invite's knock (D233), keyed by Ki.
    public static func invite(
        gatewayKey: Data, inviteKey ki: Data, time: Int64,
        ephemeral: Curve25519.KeyAgreement.PrivateKey = .init()
    ) throws -> Data {
        try seal(gatewayKey: gatewayKey, ephemeral: ephemeral, kind: kindInvite, time: time, who: inviteWho(ki)) { message in
            Data(HMAC<SHA256>.authenticationCode(for: message, using: SymmetricKey(data: ki))) + Data(count: 32)
        }
    }

    static func seal(
        gatewayKey s: Data, ephemeral: Curve25519.KeyAgreement.PrivateKey, kind: UInt8, time: Int64, who: Data,
        prove: (Data) throws -> Data
    ) throws -> Data {
        guard let gateway = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: s) else { throw Failure.key }
        let e = ephemeral.publicKey.rawRepresentation
        var body = Data([kind, 0])
        withUnsafeBytes(of: UInt64(bitPattern: time).bigEndian) { body.append(contentsOf: $0) }
        body.append(who)
        let proof = try prove(messagePrefix + s + e + body)
        guard proof.count == 64 else { throw Failure.seal }
        body.append(proof)
        let shared = try ephemeral.sharedSecretFromKeyAgreement(with: gateway)
        let key = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: e + s, sharedInfo: info, outputByteCount: 32)
        let head = Data([version]) + e
        let sealed = try ChaChaPoly.seal(body, using: key, nonce: ChaChaPoly.Nonce(data: Data(count: 12)), authenticating: head)
        let datagram = head + sealed.ciphertext + sealed.tag
        guard datagram.count == size else { throw Failure.seal }
        return datagram
    }
}

// MARK: - Sending

/// One address of the knock's host: a `sockaddr` as bytes.
public struct KnockAddress: Hashable, Sendable {
    public let family: Int32
    public let bytes: Data
}

/// Sends knocks. `UDPKnockSender` is the real one; tests a stand-in.
public protocol KnockSending: Sendable {
    /// The host's addresses from the last look-up, if it is recent; nil: not looked up (yet).
    func cachedAddresses(host: String, port: Int) -> [KnockAddress]?
    /// Looks the host up (the system's resolver): at most one address of each family (IPv4, IPv6), as
    /// the system may connect over either.
    func resolve(host: String, port: Int) async -> [KnockAddress]
    func send(_ datagram: Data, to address: KnockAddress)
}

/// Plain UDP sockets: `getaddrinfo` off the caller's thread, one datagram per `sendto`, nothing read back.
public final class UDPKnockSender: KnockSending {
    public static let shared = UDPKnockSender()
    static let cacheFor: TimeInterval = 120
    private let cache = Mutex<[String: (at: Date, addresses: [KnockAddress])]>([:])

    public init() {}

    public func cachedAddresses(host: String, port: Int) -> [KnockAddress]? {
        cache.withLock { cache in
            guard let kept = cache["\(host):\(port)"], Date().timeIntervalSince(kept.at) < Self.cacheFor else { return nil }
            return kept.addresses
        }
    }

    public func resolve(host: String, port: Int) async -> [KnockAddress] {
        let addresses = await withCheckedContinuation { (done: CheckedContinuation<[KnockAddress], Never>) in
            DispatchQueue.global(qos: .userInitiated).async { done.resume(returning: Self.lookUp(host: host, port: port)) }
        }
        if !addresses.isEmpty {
            cache.withLock { $0["\(host):\(port)"] = (Date(), addresses) }
        }
        return addresses
    }

    static func lookUp(host: String, port: Int) -> [KnockAddress] {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_DGRAM
        hints.ai_protocol = IPPROTO_UDP
        var list: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &list) == 0, let first = list else { return [] }
        defer { freeaddrinfo(first) }
        var found: [Int32: KnockAddress] = [:]
        var next: UnsafeMutablePointer<addrinfo>? = first
        while let info = next {
            let family = info.pointee.ai_family
            if (family == AF_INET || family == AF_INET6), found[family] == nil, let address = info.pointee.ai_addr {
                found[family] = KnockAddress(family: family, bytes: Data(bytes: address, count: Int(info.pointee.ai_addrlen)))
            }
            next = info.pointee.ai_next
        }
        return found.keys.sorted().compactMap { found[$0] }
    }

    public func send(_ datagram: Data, to address: KnockAddress) {
        let fd = socket(address.family, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return }
        defer { close(fd) }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        _ = datagram.withUnsafeBytes { body in
            address.bytes.withUnsafeBytes { raw in
                sendto(fd, body.baseAddress, body.count, 0, raw.baseAddress!.assumingMemoryBound(to: sockaddr.self), socklen_t(raw.count))
            }
        }
    }
}

// MARK: - The knocker

/// Decides when to knock, and knocks. **Before a session's first request to the server, and before one after
/// the session sat idle longer than `idleGap`** (the gateway closes an idle connection after 60 s, and the
/// token iOS then sends may be too old or used too often). One knock covers every session that starts within
/// `sharedFor` (a launch starts several: the API, the stream, the server's tab, the covers). Not on a timer,
/// never for another server, never without a descriptor from that server's add-on.
public final class Knocker: Sendable {
    public static let idleGap: TimeInterval = 50
    public static let sharedFor: TimeInterval = 3
    /// The two copies of each datagram (the same bytes: the gateway takes the first that arrives).
    static let copies = 2

    private struct State {
        /// Each session's last request (by the session object's identity) and its origin.
        var sessions: [ObjectIdentifier: Date] = [:]
        /// The last knock to each origin.
        var lastKnock: [String: Date] = [:]
    }

    let descriptors: KnockDescriptors
    let sender: any KnockSending
    private let now: @Sendable () -> Date
    private let state = Mutex(State())

    public init(
        descriptors: KnockDescriptors = .shared, sender: any KnockSending = UDPKnockSender.shared,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.descriptors = descriptors
        self.sender = sender
        self.now = now
    }

    /// Notes a request on `session` to `origin` and says whether to knock first.
    func needsKnock(origin: DeviceOrigin, session: ObjectIdentifier) -> Bool {
        let at = now()
        return state.withLock { state in
            let previous = state.sessions[session]
            state.sessions[session] = at
            if state.sessions.count > 64 {
                state.sessions = state.sessions.filter { at.timeIntervalSince($0.value) < 600 }
            }
            if let previous, at.timeIntervalSince(previous) < Self.idleGap { return false }
            if let last = state.lastKnock[origin.text], at.timeIntervalSince(last) < Self.sharedFor { return false }
            state.lastKnock[origin.text] = at
            return true
        }
    }

    /// Knocks at `origin` for `session` where `needsKnock` says so, with the device's key (`key`, read only
    /// then), after looking the host up if it must (an async request can wait for that).
    func knock(origin: DeviceOrigin, session: ObjectIdentifier, key: () -> (any DeviceKey)?) async {
        guard let entry = descriptors.entry(for: origin), let descriptor = entry.descriptor,
              needsKnock(origin: origin, session: session), let key = key() else { return }
        for port in descriptor.ports {
            let addresses: [KnockAddress]
            if let cached = sender.cachedAddresses(host: origin.host, port: port) {
                addresses = cached
            } else {
                addresses = await sender.resolve(host: origin.host, port: port)
            }
            send(descriptor: descriptor, offset: entry.offset, key: key, to: addresses)
        }
    }

    /// `knock`, at once, for a caller that can't wait: where the host's addresses aren't known yet, nothing
    /// is sent (it would arrive after the connection's first packet) and they're looked up for next time.
    func knockNow(origin: DeviceOrigin, session: ObjectIdentifier, key: () -> (any DeviceKey)?) {
        guard let entry = descriptors.entry(for: origin), let descriptor = entry.descriptor,
              needsKnock(origin: origin, session: session), let key = key() else { return }
        for port in descriptor.ports {
            if let addresses = sender.cachedAddresses(host: origin.host, port: port) {
                send(descriptor: descriptor, offset: entry.offset, key: key, to: addresses)
            } else {
                let sender = sender
                Task.detached { _ = await sender.resolve(host: origin.host, port: port) }
            }
        }
    }

    /// The sending, without waiting for anything: a datagram of its own for each address (the gateway
    /// takes a datagram once, from one address).
    func send(descriptor: KnockDescriptor, offset: TimeInterval, key: any DeviceKey, to addresses: [KnockAddress]) {
        let time = Int64((now().timeIntervalSince1970 + offset).rounded(.down))
        let spki = key.subjectPublicKeyInfo
        for address in addresses {
            guard let datagram = try? KnockDatagram.device(gatewayKey: descriptor.key, spki: spki, time: time, sign: key.sign) else { continue }
            for _ in 0..<Self.copies { sender.send(datagram, to: address) }
        }
    }
}

extension DeviceCertificates {
    /// Whether `origin` takes knocks, as far as this phone knows (an add-on's answer from there, or its DNS
    /// record): such an address is asked over HTTP/3 first (`prefersHTTP3(for:)`, N79).
    func takesKnocks(_ url: URL) -> Bool {
        guard let origin = DeviceOrigin(url) else { return false }
        return knocker.descriptors.descriptor(for: origin) != nil
    }

    /// The profile whose key knocks at `origin`: the signed-in one where its request or certificate is for
    /// there, else any profile's that is (a sign-in being checked, or its approval screens; N79).
    func knockingProfile(at origin: DeviceOrigin) -> UUID? {
        if let profile = signedInProfile, records.record(for: profile).belongs(to: origin) { return profile }
        return records.profile(at: origin)
    }

    /// Knocks before a request to `url` on `session` where HTTP/3 is tried there (`prefersHTTP3(for:)`), its
    /// add-on (or DNS) advertised a knock, a profile here holds a key for that address, and the knocker says
    /// this session needs one. **Returns at once for every other server** (a plain one never gets past the
    /// first line).
    public func knock(before url: URL, on session: URLSession) async {
        guard prefersHTTP3(for: url), let origin = DeviceOrigin(url), let profile = knockingProfile(at: origin) else { return }
        let keys = keyStore
        await knocker.knock(origin: origin, session: ObjectIdentifier(session)) { keys.key(for: profile) }
    }

    /// `knock(before:on:)` for a caller that can't wait (the stream feed starts its tasks on its own queue):
    /// sends now where the host's addresses are known (the API's first knock looked them up), never blocks
    /// on a look-up.
    public func knockSoon(before url: URL, on session: URLSession) {
        guard prefersHTTP3(for: url), let origin = DeviceOrigin(url), let profile = knockingProfile(at: origin) else { return }
        let keys = keyStore
        knocker.knockNow(origin: origin, session: ObjectIdentifier(session)) { keys.key(for: profile) }
    }

    /// An invite's knock (D233, N79) at `origin` before a new phone's `hello` and `request` there, where the
    /// address takes knocks: Ki from the code and the username (off the caller's thread: 600 000 rounds),
    /// one datagram per address family, twice each. Nothing for an address with no descriptor.
    public func knockWithInvite(at origin: DeviceOrigin, code: String, username: String) async {
        guard let entry = knocker.descriptors.entry(for: origin), let descriptor = entry.descriptor else { return }
        let ki = await Task.detached(priority: .userInitiated) { KnockDatagram.inviteKey(code: code, username: username) }.value
        guard ki.count == 32 else { return }
        let time = Int64((Date().timeIntervalSince1970 + entry.offset).rounded(.down))
        let sender = knocker.sender
        for port in descriptor.ports {
            for address in await sender.resolve(host: origin.host, port: port) {
                guard let datagram = try? KnockDatagram.invite(gatewayKey: descriptor.key, inviteKey: ki, time: time) else { continue }
                for _ in 0..<Knocker.copies { sender.send(datagram, to: address) }
            }
        }
    }
}
