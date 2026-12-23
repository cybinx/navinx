#if DEBUG
import AppKit
import DeviceIdentity
import Foundation
import Security

/// Plan rule 7 (`docs/mac/plan.md`, "Rules from M0"), debug builds only: `-KeychainSelfCheck <port>` runs it at
/// launch, prints `SelfCheck` lines (counts and yes/no only, never an item's content) and quits. It makes a
/// throwaway profile's Secure Enclave key and a self-made certificate through `KeychainDeviceKeys`, reads the
/// identity back, signs with it, presents it to a TLS 1.3 server on 127.0.0.1:`port` that asks for a client
/// certificate (a default session and a background one), counts what a data-protection listing sees, and deletes
/// exactly the two items it made (by the throwaway profile's tag and label). It never deletes anything else.
enum KeychainSelfCheck {
    static var port: Int? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-KeychainSelfCheck"), arguments.count > index + 1 else { return nil }
        return Int(arguments[index + 1])
    }

    static func runIfAsked() {
        guard let port else { return }
        Task.detached {
            let passed = await run(port: port)
            report("result \(passed ? "PASS" : "FAIL")")
            exit(passed ? 0 : 1)
        }
    }

    nonisolated static func report(_ line: String) {
        print("SelfCheck \(line)")
        fflush(stdout)
    }

    nonisolated static func run(port: Int) async -> Bool {
        let store = KeychainDeviceKeys()
        let profile = UUID()
        var passed = true
        func check(_ name: String, _ ok: Bool) {
            report("\(name): \(ok ? "yes" : "NO")")
            if !ok { passed = false }
        }
        defer {
            // Exactly what this run made: the throwaway profile's certificate (by its label) and key (by its tag).
            store.remove(profile: profile)
            let left = (store.key(for: profile) != nil ? 1 : 0) + (store.hasCertificate(for: profile) ? 1 : 0)
            report("cleanup: items left behind \(left)")
            if left != 0 { passed = false }
        }

        // 1. The key, in the Secure Enclave.
        let key: any DeviceKey
        do {
            key = try store.makeKey(for: profile)
        } catch {
            report("make key: NO (status \((error as? KeychainDeviceKeys.Failure)?.status ?? 0))")
            return false
        }
        check("key made", !key.point.isEmpty)
        let keyAttributes = attributes(of: [
            kSecClass: kSecClassKey, kSecAttrApplicationTag: Data("navinx.device-key.\(profile.uuidString)".utf8),
        ])
        check("key in the Secure Enclave", (keyAttributes?[kSecAttrTokenID as String] as? String) == (kSecAttrTokenIDSecureEnclave as String))
        // A Secure Enclave key's accessibility is inside its access control, not the plain attribute.
        report("key accessibility attribute \(keyAttributes?[kSecAttrAccessible as String] as? String ?? "none"), access control \(keyAttributes?[kSecAttrAccessControl as String] == nil ? "none" : "present")")
        report("software key with the same access control reads \(softwareKeyAccessibility() ?? "none")")
        check("key after first unlock, this device only", (keyAttributes?[kSecAttrAccessible as String] as? String) == (kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String))

        // 2. A certificate beside it.
        let certificate: Data
        do {
            certificate = try SelfMadeCertificate.make(for: key)
            try store.storeCertificate(certificate, for: profile)
        } catch {
            report("store certificate: NO (status \((error as? KeychainDeviceKeys.Failure)?.status ?? 0))")
            return false
        }
        check("certificate kept under its label", store.hasCertificate(for: profile))
        let certificateAttributes = attributes(of: [
            kSecClass: kSecClassCertificate, kSecAttrLabel: "navinx.device-certificate.\(profile.uuidString)",
        ])
        check("certificate after first unlock, this device only", (certificateAttributes?[kSecAttrAccessible as String] as? String) == (kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String))

        // 3. The identity, and a signature with it.
        guard let identity = store.identity(for: profile) else {
            report("identity found: NO")
            return false
        }
        check("identity found", true)
        var privateKey: SecKey?
        var identityCertificate: SecCertificate?
        SecIdentityCopyPrivateKey(identity, &privateKey)
        SecIdentityCopyCertificate(identity, &identityCertificate)
        let message = Data("navinx self-check".utf8)
        var signed = false
        if let privateKey, let identityCertificate, let publicKey = SecCertificateCopyKey(identityCertificate),
           let signature = SecKeyCreateSignature(privateKey, .ecdsaSignatureMessageX962SHA256, message as CFData, nil) {
            signed = SecKeyVerifySignature(publicKey, .ecdsaSignatureMessageX962SHA256, message as CFData, signature, nil)
        }
        check("identity signs (checked by its certificate)", signed)
        check("identity's certificate is the one stored", identityCertificate.map { SecCertificateCopyData($0) as Data } == certificate)

        // 4. The identity as a URLCredential, against a TLS 1.3 server asking for a client certificate.
        let url = URL(string: "https://127.0.0.1:\(port)/")!
        let credential = URLCredential(identity: identity, certificates: nil, persistence: .forSession)
        let plain = await SelfCheckSession.fetch(url, credential: credential, background: false)
        check("default session: client certificate asked for", plain.clientChallenges > 0)
        check("default session: TLS 1.3 answered 200", plain.status == 200)
        let background = await SelfCheckSession.fetch(url, credential: credential, background: true)
        check("background session: client certificate asked for", background.clientChallenges > 0)
        check("background session: TLS 1.3 answered 200", background.status == 200)

        // 5. What a data-protection listing sees: counts only, by whose group.
        let ownGroup = certificateAttributes?[kSecAttrAccessGroup as String] as? String
        for (name, itemClass) in [("passwords", kSecClassGenericPassword), ("keys", kSecClassKey), ("certificates", kSecClassCertificate)] {
            let groups = listGroups(itemClass)
            let own = groups.filter { $0 == ownGroup }.count
            let shared = groups.filter { $0 == "group.com.cybinx.navinx.shared" || ($0?.hasSuffix(".group.com.cybinx.navinx.shared") ?? false) }.count
            let other = groups.count - own - shared
            report("listing \(name): \(groups.count) seen, \(own) the app's group, \(shared) the app group, \(other) other")
            if other != 0 { passed = false }
        }
        check("own group is the app's (team prefix, the app's id)", ownGroup?.hasSuffix(".com.cybinx.navinx.app") ?? false)
        return passed
    }

    /// A throwaway software key made with the access control `KeychainDeviceKeys` gives a Secure Enclave key
    /// (after first unlock, this device only), its plain accessibility attribute read back, then deleted by its
    /// own tag: whether that attribute says anything for a key with an access control.
    nonisolated private static func softwareKeyAccessibility() -> String? {
        let tag = Data("navinx.selfcheck.\(UUID().uuidString)".utf8)
        guard let access = SecAccessControlCreateWithFlags(
            nil, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly, [], nil
        ) else { return nil }
        let made = SecKeyCreateRandomKey(KeychainQuery.make([
            kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeySizeInBits: 256,
            kSecPrivateKeyAttrs: KeychainQuery.attributes([
                kSecAttrIsPermanent: true, kSecAttrApplicationTag: tag, kSecAttrAccessControl: access,
            ]),
        ]), nil)
        defer { SecItemDelete(KeychainQuery.make([kSecClass: kSecClassKey, kSecAttrApplicationTag: tag])) }
        guard made != nil else { return "not made" }
        return attributes(of: [kSecClass: kSecClassKey, kSecAttrApplicationTag: tag])?[kSecAttrAccessible as String] as? String
    }

    /// One item's attributes (the query names exactly one of this run's items).
    nonisolated private static func attributes(of query: [CFString: Any]) -> [String: Any]? {
        var query = query
        query[kSecReturnAttributes] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(KeychainQuery.make(query), &result) == errSecSuccess else { return nil }
        return result as? [String: Any]
    }

    /// The access group of every item of `itemClass` the app can list (read only; only the groups are kept).
    nonisolated private static func listGroups(_ itemClass: CFString) -> [String?] {
        var result: CFTypeRef?
        let status = SecItemCopyMatching(KeychainQuery.make([
            kSecClass: itemClass, kSecReturnAttributes: true, kSecMatchLimit: kSecMatchLimitAll,
        ]), &result)
        guard status == errSecSuccess, let items = result as? [[String: Any]] else { return [] }
        return items.map { $0[kSecAttrAccessGroup as String] as? String }
    }
}

/// A minimal self-signed X.509 certificate for a device key (the self-check only; as `NavinxTests`' helper).
private enum SelfMadeCertificate {
    nonisolated static func make(for key: any DeviceKey) throws -> Data {
        func element(_ tag: UInt8, _ content: Data) -> Data {
            var out = Data([tag])
            if content.count < 0x80 {
                out.append(UInt8(content.count))
            } else if content.count < 0x100 {
                out.append(contentsOf: [0x81, UInt8(content.count)])
            } else {
                out.append(contentsOf: [0x82, UInt8(content.count >> 8), UInt8(content.count & 0xFF)])
            }
            out.append(content)
            return out
        }
        func sequence(_ parts: Data...) -> Data { element(0x30, parts.reduce(Data(), +)) }
        let ecdsaSHA256 = Data([0x06, 0x08, 0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x04, 0x03, 0x02])
        let commonName = Data([0x06, 0x03, 0x55, 0x04, 0x03])
        let name = sequence(element(0x31, sequence(commonName, element(0x0C, Data("navinx self-check".utf8)))))
        let validity = sequence(element(0x17, Data("260101000000Z".utf8)), element(0x17, Data("361231000000Z".utf8)))
        let tbs = sequence(
            element(0xA0, element(0x02, Data([2]))),
            element(0x02, Data([1])),
            sequence(ecdsaSHA256),
            name,
            validity,
            name,
            key.subjectPublicKeyInfo
        )
        let signature = try key.sign(tbs)
        return sequence(tbs, sequence(ecdsaSHA256), element(0x03, Data([0]) + signature))
    }
}

/// One request to the local server, answering its challenges: the server's own self-made certificate is
/// trusted for 127.0.0.1 only; a client-certificate challenge gets the credential.
private nonisolated final class SelfCheckSession: NSObject, URLSessionDataDelegate, URLSessionDownloadDelegate, @unchecked Sendable {
    struct Outcome: Sendable {
        var status = 0
        var clientChallenges = 0
    }

    private let credential: URLCredential
    private let lock = NSLock()
    private var outcome = Outcome()
    private var finish: CheckedContinuation<Outcome, Never>?

    private init(credential: URLCredential) {
        self.credential = credential
    }

    static func fetch(_ url: URL, credential: URLCredential, background: Bool) async -> Outcome {
        let delegate = SelfCheckSession(credential: credential)
        let configuration = background
            ? URLSessionConfiguration.background(withIdentifier: "com.cybinx.navinx.app.selfcheck.\(UUID().uuidString)")
            : URLSessionConfiguration.ephemeral
        configuration.tlsMinimumSupportedProtocolVersion = .TLSv13
        configuration.timeoutIntervalForRequest = 20
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        let outcome = await withCheckedContinuation { continuation in
            delegate.lock.withLock { delegate.finish = continuation }
            if background {
                session.downloadTask(with: url).resume()
            } else {
                session.dataTask(with: url).resume()
            }
            // A request the server never answers: the check fails rather than hangs.
            DispatchQueue.global().asyncAfter(deadline: .now() + 40) { delegate.complete() }
        }
        session.invalidateAndCancel()
        return outcome
    }

    private func complete() {
        let (continuation, outcome) = lock.withLock { () -> (CheckedContinuation<Outcome, Never>?, Outcome) in
            defer { finish = nil }
            return (finish, outcome)
        }
        continuation?.resume(returning: outcome)
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        let space = challenge.protectionSpace
        switch space.authenticationMethod {
        case NSURLAuthenticationMethodServerTrust where space.host == "127.0.0.1":
            completionHandler(.useCredential, space.serverTrust.map(URLCredential.init(trust:)))
        case NSURLAuthenticationMethodClientCertificate:
            lock.withLock { outcome.clientChallenges += 1 }
            completionHandler(.useCredential, credential)
        default:
            completionHandler(.performDefaultHandling, nil)
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        if let error { KeychainSelfCheck.report("request error \((error as NSError).domain) \((error as NSError).code)") }
        lock.withLock { outcome.status = (task.response as? HTTPURLResponse)?.statusCode ?? 0 }
        complete()
    }
}
#endif
