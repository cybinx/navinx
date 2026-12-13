import Foundation
import Synchronization
import Testing
@testable import DeviceIdentity

/// C110 (D285, D288): HTTP/3 first and TLS 1.3 only at a server this device is enrolled at (its main
/// address). A plain Navidrome server (no device certificate) gets the request it always got: no HTTP/3
/// preference, nothing else, and sessions with the TLS 1.2 floor iOS already used.
@Suite(.serialized)
struct HTTP3PreferenceTests {
    let main = URL(string: "https://music.example")!

    private func certificates(enrolled: Bool, switchOn: Bool = true) -> DeviceCertificates {
        let records = DeviceRecords(defaults: UserDefaults(suiteName: "c110-\(UUID())")!)
        let profile = UUID()
        if enrolled { records.set(DeviceRecords.Record(origin: DeviceOrigin(main)!.text), for: profile) }
        let certificates = DeviceCertificates(store: MemoryKeys(), records: records, http3Switch: { switchOn })
        certificates.use(profile: profile, server: main)
        return certificates
    }

    private func request(_ path: String) -> URLRequest {
        var request = URLRequest(url: main.appending(path: path), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    /// No device certificate here: nothing changes, at the main address or another, and the floor is 1.2.
    @Test func aServerWithoutACertificateIsUntouched() {
        let certificates = certificates(enrolled: false)
        for url in [main.appending(path: "rest/ping"), URL(string: "https://other.example/rest/ping")!, URL(string: "http://home.example:4533/rest/ping")!] {
            #expect(!certificates.prefersHTTP3(for: url))
        }
        let before = request("rest/stream")
        var after = before
        #expect(!certificates.prepare(&after))
        #expect(after == before)
        #expect(!after.assumesHTTP3Capable)
        #expect(after.allHTTPHeaderFields == before.allHTTPHeaderFields)
        #expect(certificates.tlsFloor() == .TLSv12)
    }

    /// Enrolled at the main address: HTTP/3 first and TLS 1.3 there, and only there.
    @Test func theDeviceServerGetsHTTP3AndTLS13() {
        let certificates = certificates(enrolled: true)
        var request = request("rest/ping")
        #expect(certificates.prepare(&request))
        #expect(request.assumesHTTP3Capable)
        #expect(certificates.tlsFloor() == .TLSv13)
        #expect(!certificates.prefersHTTP3(for: URL(string: "https://music.example:8443/rest/ping")!))
        #expect(!certificates.prefersHTTP3(for: URL(string: "http://music.example/rest/ping")!))
        #expect(!certificates.prefersHTTP3(for: URL(string: "https://other.example/rest/ping")!))
        // A sign-in being checked elsewhere keeps 1.2 whoever is signed in.
        #expect(certificates.tlsFloor(for: DeviceLogin(profile: UUID(), server: URL(string: "https://other.example")!)) == .TLSv12)
        // The debug switch off: HTTP/2 as before, the floor unchanged.
        let off = self.certificates(enrolled: true, switchOn: false)
        #expect(!off.prefersHTTP3(for: main.appending(path: "rest/ping")))
        #expect(off.tlsFloor() == .TLSv13)
    }

    /// The shipped switch is on (in tests no launch argument is set).
    @Test func theDefaultSwitchIsOn() {
        #expect(DeviceCertificates.http3LaunchSwitch())
    }

    /// Over HTTP/3 a refused certificate reads as -1005 (C108, Q5): the check over HTTP/2 turns it into the
    /// refusal, and the request itself goes once.
    @Test func aLostHTTP3ConnectionThatIsARefusalSaysSo() async {
        StubProtocol.reset(checkAnswer: .failure(.clientCertificateRequired))
        let certificates = certificates(enrolled: true)
        let error = await #expect(throws: URLError.self) {
            _ = try await certificates.data(for: request("rest/ping"), on: StubProtocol.session())
        }
        #expect(error?.code == .clientCertificateRequired)
        #expect(StubProtocol.counts() == (requests: 1, checks: 1))
    }

    /// A lost HTTP/3 connection where HTTP/2 gets through: the first failure stands, nothing sent twice.
    @Test func aLostHTTP3ConnectionThatIsNotARefusalStands() async {
        StubProtocol.reset(checkAnswer: .success(302))
        let certificates = certificates(enrolled: true)
        let error = await #expect(throws: URLError.self) {
            _ = try await certificates.data(for: request("rest/ping"), on: StubProtocol.session())
        }
        #expect(error?.code == .networkConnectionLost)
        #expect(StubProtocol.counts() == (requests: 1, checks: 1))
    }

    /// A plain server's -1005 is passed on as it is, with no check.
    @Test func aPlainServersLostConnectionIsNotChecked() async {
        StubProtocol.reset(checkAnswer: .failure(.clientCertificateRequired), plainFails: true)
        let certificates = certificates(enrolled: false)
        let error = await #expect(throws: URLError.self) {
            _ = try await certificates.data(for: request("rest/ping"), on: StubProtocol.session())
        }
        #expect(error?.code == .networkConnectionLost)
        #expect(StubProtocol.counts() == (requests: 1, checks: 0))
    }
}

/// Fails an HTTP/3 request (or any, with `plainFails`) as a lost connection, and answers the HEAD check
/// with `checkAnswer`.
final class StubProtocol: URLProtocol, @unchecked Sendable {
    enum Answer: Sendable { case success(Int), failure(URLError.Code) }
    private struct State { var checkAnswer: Answer = .success(200); var plainFails = false; var requests = 0; var checks = 0 }
    private static let state = Mutex(State())

    static func reset(checkAnswer: Answer, plainFails: Bool = false) {
        state.withLock { $0 = State(checkAnswer: checkAnswer, plainFails: plainFails) }
    }
    static func counts() -> (requests: Int, checks: Int) { state.withLock { ($0.requests, $0.checks) } }
    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        return URLSession(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let isCheck = request.httpMethod == "HEAD"
        let h3 = request.assumesHTTP3Capable
        let answer: Answer = Self.state.withLock { state in
            if isCheck {
                state.checks += 1
                return h3 ? .failure(.badURL) : state.checkAnswer
            }
            state.requests += 1
            return h3 || state.plainFails ? .failure(.networkConnectionLost) : .success(200)
        }
        switch answer {
        case .failure(let code):
            client?.urlProtocol(self, didFailWithError: URLError(code))
        case .success(let status):
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/2", headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
        }
    }
}
