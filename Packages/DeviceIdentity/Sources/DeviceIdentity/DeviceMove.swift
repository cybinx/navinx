import Foundation
import Security

/// An enrolment following its server to a new address (N79, D304): the owner changed a saved server's
/// address (Edit Server) to another name of the same server. The certificate is presented there **once**,
/// over a session of its own, for a renewal; the move happens only when the new address issues a new
/// certificate **for this device's key, signed by the same device CA** as the one held (the issuer kept
/// with it): only a server holding that CA's private key can, so a different server learns nothing it could
/// use and can never take the enrolment. Then the record, the certificate, the knock and with them HTTP/3,
/// TLS 1.3 and the certificate's presentation are for the new address. Anything short of that (no answer, a
/// refusal, another CA, another key) leaves everything as it was, at the old address.
public enum DeviceMove {
    /// How long the proof may take.
    public static let timeout: TimeInterval = 15

    /// Tries the move of `profile`'s enrolment to `origin` (`baseURL` its main address). `api`: the
    /// enrolment routes there (the new login); `lookup`: DNS, asked only when no descriptor is known for
    /// either address. True when moved.
    @discardableResult
    public static func attempt(
        profile: UUID, to origin: DeviceOrigin, api: any EnrollAPI, keys: any DeviceKeyStore, records: DeviceRecords,
        knocks: KnockDescriptors, sender: (any KnockSending)?, lookup: (any KnockLookup)?, certificates: DeviceCertificates?
    ) async -> Bool {
        let record = records.record(for: profile)
        guard let old = record.origin, old != origin.text, record.request == nil, let issuer = record.issuer,
              keys.hasCertificate(for: profile), let key = keys.key(for: profile),
              let csr = try? key.certificateRequest() else { return false }
        // The knock: the new address's own, else the old address's (the same server's gateway, if it is),
        // else its DNS record.
        let oldEntry = DeviceOrigin(text: old).flatMap { knocks.entry(for: $0) }
        var descriptor = knocks.descriptor(for: origin) ?? oldEntry?.descriptor
        if descriptor == nil, let lookup { descriptor = await lookup.descriptor(for: origin.host) }
        if let descriptor, let sender {
            let time = Int64((Date().timeIntervalSince1970 + (oldEntry?.offset ?? 0)).rounded(.down))
            let spki = key.subjectPublicKeyInfo
            for port in descriptor.ports {
                for address in await sender.resolve(host: origin.host, port: port) {
                    guard let datagram = try? KnockDatagram.device(gatewayKey: descriptor.key, spki: spki, time: time, sign: key.sign)
                    else { continue }
                    for _ in 0..<Knocker.copies { sender.send(datagram, to: address) }
                }
            }
        }
        // The proof's own session: TLS 1.3, this certificate for that host and port only, nothing kept.
        var proof = api
        var session: URLSession?
        if let identity = keys.identity(for: profile) {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.urlCache = nil
            configuration.httpCookieStorage = nil
            configuration.tlsMinimumSupportedProtocolVersion = .TLSv13
            configuration.timeoutIntervalForRequest = timeout
            let delegate = MoveProofDelegate(
                host: origin.host, port: origin.port, identity: identity,
                issuer: SecCertificateCreateWithData(nil, issuer as CFData)
            )
            let made = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
            session = made
            proof = api.over(made, http3: descriptor != nil)
        }
        defer { session?.invalidateAndCancel() }
        guard case .renewed(let issued) = await proof.renew(csr: csr),
              CertificateKey.certificate(issued.certificate, isFor: key),
              CertificateKey.certificate(issued.certificate, isIssuedBy: issuer),
              (try? keys.storeCertificate(issued.certificate, for: profile)) != nil else { return false }
        records.set(
            DeviceRecords.Record(renewAfter: issued.renewAfter, issuer: issued.issuer ?? issuer, origin: origin.text),
            for: profile
        )
        // The renewal's answer told the new address's knock where it had one (`EnrollClient`); a descriptor
        // that got the proof in is kept where it didn't.
        if knocks.descriptor(for: origin) == nil, let descriptor {
            knocks.learn(fromDNS: descriptor, origin: origin)
        }
        certificates?.refresh()
        return true
    }
}

extension DeviceOrigin {
    /// From a record's `text` (`https://host:port`).
    public init?(text: String) {
        guard let url = URL(string: text), let origin = DeviceOrigin(url) else { return nil }
        self = origin
    }
}

/// The move's proof session: answers a client-certificate challenge from the new address with the
/// certificate held, everything else the system's default; never follows a redirect.
final class MoveProofDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let host: String
    private let port: Int
    private let credential: URLCredential

    init(host: String, port: Int, identity: SecIdentity, issuer: SecCertificate?) {
        self.host = host
        self.port = port
        credential = URLCredential(identity: identity, certificates: issuer.map { [$0] }, persistence: .none)
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge
    ) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        let space = challenge.protectionSpace
        guard space.authenticationMethod == NSURLAuthenticationMethodClientCertificate,
              space.host.lowercased() == host, (space.port == 0 ? 443 : space.port) == port else {
            return (.performDefaultHandling, nil)
        }
        return (.useCredential, credential)
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        nil
    }
}
