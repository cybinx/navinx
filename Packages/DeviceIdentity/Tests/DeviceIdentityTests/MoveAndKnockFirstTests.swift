import CryptoKit
import Foundation
import Testing
@testable import DeviceIdentity

/// N79 (D304): the DNS record's format, the issuer check a move rests on, the move itself, and a new phone's
/// invite knock before `hello` and the request at a knock-only address.
struct KnockRecordTests {
    let key = Data(repeating: 7, count: 32)

    @Test func readsTheRecordInAnyOrder() {
        let b64 = key.base64EncodedString()
        #expect(KnockDescriptor(txt: "v=1 ports=443 key=\(b64)") == KnockDescriptor(ports: [443], key: key))
        #expect(KnockDescriptor(txt: "key=\(b64)  every=45 ports=443,8443 v=1") == KnockDescriptor(ports: [443, 8443], key: key))
        for bad in ["v=2 ports=443 key=\(b64)", "v=1 ports=0 key=\(b64)", "v=1 key=\(b64)", "v=1 ports=443 key=AAAA", "hello"] {
            #expect(KnockDescriptor(txt: bad) == nil)
        }
        #expect(KnockDescriptor.recordName(for: "K.Example.org") == "_navinx-knock._udp.k.example.org")
    }

    @Test func joinsTheRecordsStrings() {
        let rdata = Data([3]) + Data("v=1".utf8) + Data([9]) + Data("ports=443".utf8)
        #expect(TXTQuery.text(rdata) == "v=1 ports=443")
    }

    /// DNS speaks for an address only until its add-on does, and a known descriptor isn't "new".
    @Test func dnsKeepsTheDailyHelloDue() {
        let knocks = KnockDescriptors(defaults: UserDefaults(suiteName: "n79-\(UUID())")!)
        let origin = DeviceOrigin(host: "k.example", port: 443)
        let descriptor = KnockDescriptor(ports: [443], key: key)
        #expect(knocks.learn(fromDNS: descriptor, origin: origin))
        #expect(!knocks.learn(fromDNS: descriptor, origin: origin))
        #expect(knocks.isDue(origin))
        #expect(knocks.descriptor(for: origin) == descriptor)
    }
}

struct IssuerTests {
    @Test func onlyTheSameAuthoritysCertificatePasses() throws {
        let authority = SoftwareDeviceKey(), stranger = SoftwareDeviceKey(), device = SoftwareDeviceKey()
        let ca = try TestCertificate.make(for: authority)
        let issued = try TestCertificate.make(for: device, serial: 2, signer: authority)
        #expect(CertificateKey.certificate(issued, isIssuedBy: ca))
        #expect(!CertificateKey.certificate(try TestCertificate.make(for: device, serial: 3, signer: stranger), isIssuedBy: ca))
        #expect(!CertificateKey.certificate(try TestCertificate.make(for: device, serial: 4), isIssuedBy: ca))
        #expect(!CertificateKey.certificate(issued, isIssuedBy: Data([1, 2, 3])))
    }
}

@Suite(.serialized)
struct DeviceMoveTests {
    let old = DeviceOrigin(host: "music.example", port: 443)
    let new = DeviceOrigin(host: "k.example", port: 443)

    struct Setup {
        let keys = MemoryKeys()
        let records = DeviceRecords(defaults: UserDefaults(suiteName: "n79-\(UUID())")!)
        let knocks = KnockDescriptors(defaults: UserDefaults(suiteName: "n79-\(UUID())")!)
        let profile = UUID()
        let authority = SoftwareDeviceKey()
        let device: any DeviceKey
        let ca: Data

        init(old: DeviceOrigin, pending: Bool = false) throws {
            device = try keys.makeKey(for: profile)
            ca = try TestCertificate.make(for: authority)
            try keys.storeCertificate(try TestCertificate.make(for: device, signer: authority), for: profile)
            records.set(DeviceRecords.Record(request: pending ? "r" : nil, renewAfter: 1000, issuer: ca, origin: old.text), for: profile)
            knocks.learn(from: ["knock": ["v": 1, "ports": [443], "key": Data(repeating: 9, count: 32).base64EncodedString()]],
                         origin: old, offset: 0)
        }

        func move(to origin: DeviceOrigin, renewal: RenewResult, sender: RecordingSender = RecordingSender()) async -> Bool {
            let api = FakeEnroll()
            api.renewals = [renewal]
            return await DeviceMove.attempt(
                profile: profile, to: origin, api: api, keys: keys, records: records, knocks: knocks, sender: sender,
                lookup: nil, certificates: nil
            )
        }
    }

    @Test func theSameAuthorityMovesEverything() async throws {
        let setup = try Setup(old: old)
        let renewed = try TestCertificate.make(for: setup.device, serial: 2, signer: setup.authority)
        let sender = RecordingSender()
        #expect(await setup.move(to: new, renewal: .renewed(IssuedCertificate(certificate: renewed, issuer: nil, renewAfter: 5000)), sender: sender))
        #expect(setup.records.record(for: setup.profile) == DeviceRecords.Record(renewAfter: 5000, issuer: setup.ca, origin: new.text))
        #expect(setup.keys.certificates[setup.profile] == renewed)
        #expect(setup.knocks.descriptor(for: new) == setup.knocks.descriptor(for: old))
        #expect(sender.count == 4) // the old address's knock, to both families, twice each
    }

    @Test func anotherAuthorityOrNoAnswerLeavesItAll() async throws {
        let setup = try Setup(old: old)
        let before = setup.records.record(for: setup.profile)
        let held = setup.keys.certificates[setup.profile]
        let forged = try TestCertificate.make(for: setup.device, serial: 2, signer: SoftwareDeviceKey())
        #expect(!(await setup.move(to: new, renewal: .renewed(IssuedCertificate(certificate: forged, issuer: nil, renewAfter: 5000)))))
        #expect(!(await setup.move(to: new, renewal: .unreachable)))
        let otherKey = try TestCertificate.make(for: SoftwareDeviceKey(), serial: 2, signer: setup.authority)
        #expect(!(await setup.move(to: new, renewal: .renewed(IssuedCertificate(certificate: otherKey, issuer: nil, renewAfter: 5000)))))
        #expect(setup.records.record(for: setup.profile) == before)
        #expect(setup.keys.certificates[setup.profile] == held)
        #expect(setup.knocks.descriptor(for: new) == nil)
    }

    @Test func aWaitingRequestOrTheSameAddressIsNoMove() async throws {
        let waiting = try Setup(old: old, pending: true)
        let renewed = try TestCertificate.make(for: waiting.device, serial: 2, signer: waiting.authority)
        let sender = RecordingSender()
        #expect(!(await waiting.move(to: new, renewal: .renewed(IssuedCertificate(certificate: renewed, issuer: nil, renewAfter: 5000)), sender: sender)))
        #expect(sender.count == 0)
        let same = try Setup(old: old)
        #expect(!(await same.move(to: old, renewal: .unreachable)))
    }
}

@MainActor
struct KnockFirstTests {
    final class Calls: @unchecked Sendable {
        let lock = NSLock()
        var list: [String] = []
        func add(_ call: String) { lock.withLock { list.append(call) } }
    }

    /// Opened on the code step with no answer: the invite's knock (the code as typed, the username), then
    /// `hello` (here asking for App Attest), then the request with it.
    @Test func knocksThenAsksThenApplies() async {
        let calls = Calls()
        let api = FakeEnroll(hellos: [.answer(EnrollHello(devices: .required, approved: false, invited: true, attest: .optional))],
                             applies: [.filed(request: "req")])
        let flow = DeviceEnrolment(
            profile: UUID(), origin: DeviceOrigin(host: "k.example", port: 443), username: "Demo",
            hello: EnrollHello(devices: .required, approved: false, invited: true), api: api, keys: MemoryKeys(),
            records: DeviceRecords(defaults: UserDefaults(suiteName: "n79-\(UUID())")!), certificates: nil,
            device: DeviceDescription(model: "iPhone18,1", system: "iOS 27.2", app: "1.0 (1)"), deviceName: "iPhone",
            attesting: FixedAttest(), inviteKnock: { code, username in calls.add("knock \(code) \(username)") }, helloPending: true
        )
        #expect(flow.step == .enterCode(sentTo: nil))
        flow.code = "abcd-2345"
        await flow.send()
        #expect(calls.list == ["knock ABCD2345 Demo"])
        #expect(api.hellos.isEmpty)
        #expect(api.applied.count == 1 && api.applied.first?.attestKey != nil)
        if case .waiting = flow.step {} else { Issue.record("not waiting: \(flow.step)") }
    }
}

@Suite(.serialized)
struct KnockAddressTests {
    /// An address whose DNS (or add-on) gave a knock is asked over HTTP/3, and a profile whose record is for
    /// it knocks there though another is signed in; a plain address stays untouched.
    @Test func aKnockingAddressPrefersHTTP3() {
        let records = DeviceRecords(defaults: UserDefaults(suiteName: "n79-\(UUID())")!)
        let knocks = KnockDescriptors(defaults: UserDefaults(suiteName: "n79-\(UUID())")!)
        let k = DeviceOrigin(host: "k.example", port: 443)
        knocks.learn(fromDNS: KnockDescriptor(ports: [443], key: Data(repeating: 1, count: 32)), origin: k)
        let certificates = DeviceCertificates(store: MemoryKeys(), records: records, http3Switch: { true },
                                              knocker: Knocker(descriptors: knocks, sender: RecordingSender()))
        let signedIn = UUID(), other = UUID()
        certificates.use(profile: signedIn, server: URL(string: "https://music.example")!)
        #expect(certificates.prefersHTTP3(for: URL(string: "https://k.example/eq/enroll/hello")!))
        #expect(!certificates.prefersHTTP3(for: URL(string: "https://plain.example/rest/ping")!))
        #expect(certificates.knockingProfile(at: k) == nil)
        records.set(DeviceRecords.Record(request: "r", origin: k.text), for: other)
        #expect(certificates.knockingProfile(at: k) == other)
    }
}
