import DeviceIdentity
import Foundation
import Synchronization

// The app's own fetching of songs (C45, C68, C73): the session, its retry rule, which failures are the network's,
// and the watch on the server's answers. For the engine's streams (`SongBytes`) and the heads fetched ahead
// (`HeadPreloader`).

/// How a ranged load whose connection drops tries again (C68, D225): from the byte it had reached, on a
/// fresh session, after a short wait that grows, for `window` seconds from the drop. Only then does it fail
/// as before. Bytes arriving again start a new window, so a later drop in the same song gets its own.
struct FeedRetry: Sendable {
    /// The waits before each new try, the last one repeated.
    var waits: [TimeInterval]
    /// How long after the drop a load keeps trying. The gateway drops a refused device's request the
    /// same way the network does, so this is what ends it.
    var window: TimeInterval
    /// The first request's timeout, and the longest a new try's may be.
    var timeout: TimeInterval

    static let standard = FeedRetry(waits: [0.5, 1, 2, 3], window: 30, timeout: 30)

    func wait(before attempt: Int) -> TimeInterval {
        guard let last = waits.last else { return 0 }
        return attempt < waits.count ? waits[attempt] : last
    }
}

/// A request to the server under way; a `URLSessionDataTask` (tests stand in their own).
protocol FeedTask: AnyObject {
    func cancel()
}

extension URLSessionDataTask: FeedTask {}

/// Where fed loads send their requests: `FeedSession` (tests stand in their own). On `FeedSession.queue`.
protocol FeedConnections: AnyObject, Sendable {
    /// Counts the sessions made: a request remembers the one it went on.
    var generation: Int { get }
    func start(_ request: URLRequest, handler: any FeedTaskHandler) -> any FeedTask
    /// A new session for the next requests, unless one was made since `generation`'s.
    func renew(ifStill generation: Int)
    /// `action` runs once, at the next new session (a network change brings one, C68).
    func whenRenewed(_ action: @escaping @Sendable () -> Void)
}

protocol FeedTaskHandler: AnyObject, Sendable {
    func received(_ response: URLResponse) -> URLSession.ResponseDisposition
    func received(_ data: Data)
    func finished(_ error: (any Error)?)
    /// Whether its answers go to `StreamAnswers` (the app's watch on the server). Not a preload's (N89).
    var reportsAnswers: Bool { get }
}

extension FeedTaskHandler {
    var reportsAnswers: Bool { true }
}

/// Which failures are the network's (C68, D225): the connection lost, timed out or never made, no network,
/// the name not found. Not an HTTP status, not a cancel, not a refused certificate.
enum NetworkTrouble {
    /// The gateway's answers when it can't reach the server (C105): tried again as a dropped connection is.
    /// Cloudflare's own (520 to 524, 530) say the same (N123).
    static let gatewayStatuses: Set<Int> = [502, 503, 504, 520, 521, 522, 523, 524, 530]
    static let urlCodes: Set<Int> = [
        URLError.networkConnectionLost.rawValue, URLError.timedOut.rawValue, URLError.notConnectedToInternet.rawValue,
        URLError.cannotConnectToHost.rawValue, URLError.cannotFindHost.rawValue, URLError.dnsLookupFailed.rawValue,
        URLError.internationalRoamingOff.rawValue, URLError.callIsActive.rawValue, URLError.dataNotAllowed.rawValue,
        URLError.secureConnectionFailed.rawValue, URLError.cannotLoadFromNetwork.rawValue,
    ]
    static let posixCodes: Set<Int> = [
        Int(ECONNRESET), Int(ECONNABORTED), Int(ENETDOWN), Int(ENETUNREACH), Int(ENETRESET), Int(EHOSTUNREACH),
        Int(EHOSTDOWN), Int(ETIMEDOUT), Int(ENOTCONN), Int(EPIPE),
    ]

    /// `error`, or one it wraps, is one of the network's.
    static func isNetwork(_ error: any Error) -> Bool {
        var next: NSError? = error as NSError
        var depth = 0
        while let current = next, depth < 8 {
            if current.domain == NSURLErrorDomain, urlCodes.contains(current.code) { return true }
            if current.domain == NSPOSIXErrorDomain, posixCodes.contains(current.code) { return true }
            next = current.userInfo[NSUnderlyingErrorKey] as? NSError
            depth += 1
        }
        return false
    }
}

/// How the fed streams' requests ended, for the app's watch on the server (C73): an answer's HTTP status
/// (`failure` nil), else the error (`status` nil). A cancel is told too; the app weighs both. Set once.
public enum StreamAnswers {
    public typealias Report = @Sendable (_ url: URL, _ status: Int?, _ failure: (any Error)?) -> Void

    private static let report = Mutex<Report?>(nil)

    public static func observe(_ report: @escaping Report) {
        self.report.withLock { $0 = report }
    }

    static func ended(_ url: URL?, status: Int? = nil, failure: (any Error)?) {
        guard let url, let report = report.withLock({ $0 }) else { return }
        report(url, status, failure)
    }
}

/// One session for every fed stream, on the feeder's queue, answering the server's request for a
/// certificate from `DeviceCertificates`. Nothing is cached (the address carries the login).
final class FeedSession: NSObject, URLSessionDataDelegate, FeedConnections, @unchecked Sendable {
    static let shared = FeedSession()
    /// Everything here runs on this queue: the session's calls, and the fetches (`SongBytes`, `HeadPreloader`).
    static let queue = DispatchQueue(label: "navinx.stream-feeder")

    /// The whole length a 206's `Content-Range` gives (`bytes <start>-<end>/<total>`), or nil unless it
    /// starts at `offset`, ends after it and inside the total, and the total is a number (not `*`).
    static func total(contentRange: String?, offset: Int64) -> Int64? {
        guard let text = contentRange?.trimmingCharacters(in: .whitespaces),
              text.lowercased().hasPrefix("bytes ") else { return nil }
        let rest = text.dropFirst("bytes ".count).trimmingCharacters(in: .whitespaces)
        let halves = rest.split(separator: "/", omittingEmptySubsequences: false)
        guard halves.count == 2 else { return nil }
        let bounds = halves[0].split(separator: "-", omittingEmptySubsequences: false)
        func number(_ part: Substring) -> Int64? {
            guard !part.isEmpty, part.allSatisfy(\.isASCII), part.allSatisfy(\.isNumber) else { return nil }
            return Int64(part)
        }
        guard bounds.count == 2, let start = number(bounds[0]), let end = number(bounds[1]),
              let total = number(halves[1]), start == offset, end >= start, end < total else { return nil }
        return total
    }

    /// Where a part ends (the byte after its last) whose `Content-Range` leaves the whole length open
    /// (`bytes <start>-<end>/*`, N123); nil for any other, or one that doesn't start at `offset`.
    static func end(openContentRange text: String?, offset: Int64) -> Int64? {
        guard let text = text?.trimmingCharacters(in: .whitespaces), text.hasSuffix("/*"),
              let end = text.dropLast(2).split(separator: "-").last.flatMap({ Int64($0) }), end < .max,
              total(contentRange: text.dropLast() + String(end + 1), offset: offset) != nil else { return nil }
        return end + 1
    }

    /// By task, not its identifier: a renewed session numbers its tasks from 1 again.
    private var handlers: [ObjectIdentifier: any FeedTaskHandler] = [:]
    private let certificates: DeviceCertificates
    private lazy var session: URLSession = makeSession()
    private(set) var generation = 0
    /// What runs at the next new session: loads waiting to try again (C68).
    private var renewalWaiters: [@Sendable () -> Void] = []

    init(certificates: DeviceCertificates = .shared) {
        self.certificates = certificates
        super.init()
        // A certificate stored, renewed or removed, or the network changed (C68): new streams go on a new
        // session (a new handshake, where the server asks for it, on a connection that works); the old one
        // finishes the streams it's feeding.
        certificates.addConnectionReset { [weak self] in
            guard let self else { return }
            FeedSession.queue.async { self.renewSession() }
        }
    }

    private func makeSession() -> URLSession {
        let queue = OperationQueue()
        queue.underlyingQueue = FeedSession.queue
        queue.maxConcurrentOperationCount = 1
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        certificates.secure(configuration) // TLS 1.3 at a device-certificate server (D288)
        return URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
    }

    /// On `FeedSession.queue`.
    private func renewSession() {
        let old = session
        session = makeSession()
        generation += 1
        old.finishTasksAndInvalidate()
        let waiters = renewalWaiters
        renewalWaiters.removeAll()
        for waiter in waiters { waiter() }
    }

    /// On `FeedSession.queue`.
    func renew(ifStill generation: Int) {
        if generation == self.generation { renewSession() }
    }

    /// On `FeedSession.queue`.
    func whenRenewed(_ action: @escaping @Sendable () -> Void) {
        renewalWaiters.append(action)
    }

    /// On `FeedSession.queue`.
    func start(_ request: URLRequest, handler: any FeedTaskHandler) -> any FeedTask {
        var request = request
        if certificates.prepare(&request), let url = request.url { // HTTP/3 first at a device-certificate server (C110)
            certificates.knockSoon(before: url, on: session) // the session's first HTTP/3 connection (C111)
        }
        let task = session.dataTask(with: request)
        handlers[ObjectIdentifier(task)] = handler
        task.resume()
        return task
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        let (disposition, credential) = certificates.answer(challenge)
        completionHandler(disposition, credential)
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        if let http = response as? HTTPURLResponse, handlers[ObjectIdentifier(dataTask)]?.reportsAnswers ?? true {
            StreamAnswers.ended(dataTask.originalRequest?.url, status: http.statusCode, failure: nil)
        }
        completionHandler(handlers[ObjectIdentifier(dataTask)]?.received(response) ?? .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        handlers[ObjectIdentifier(dataTask)]?.received(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        if let error, handlers[ObjectIdentifier(task)]?.reportsAnswers ?? true {
            StreamAnswers.ended(task.originalRequest?.url, failure: error)
        }
        handlers.removeValue(forKey: ObjectIdentifier(task))?.finished(error)
    }
}
