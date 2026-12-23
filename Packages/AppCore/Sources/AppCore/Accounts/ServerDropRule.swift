import Foundation
import SubsonicKit

/// When the server stops answering while the app is signed in, the app goes to its downloads by itself
/// (C73, D245), on the phone and in the car. This is only the decision: it's fed the requests' outcomes and
/// the network path, each with its time, and answers whether to switch to offline mode now. No clock and no
/// network inside it; `AccountModel` feeds it, asks the server meanwhile (`ping`) and switches.
public nonisolated struct ServerDropRule: Equatable, Sendable {
    /// Every number of the rule, in one place.
    public struct Timing: Equatable, Sendable {
        /// From the first failure with no answer since: offline mode.
        public var switchAfter: Duration
        /// No network path at all for this long: offline mode, without the full wait and despite the hold.
        public var noPathGrace: Duration
        /// Back online by itself: no switch for this long, unless there's no network path.
        public var holdAfterReturn: Duration
        /// How often the server is asked (`ping`) while it's failing, so an answer can clear it.
        public var probeEvery: Duration
        /// A request with no answer yet after this counts as a failure (it carries on): a dead spot with a
        /// network path but no data times a request out only after 30 s.
        public var noAnswerAfter: Duration

        public static let standard = Timing(
            switchAfter: .seconds(10), noPathGrace: .seconds(3), holdAfterReturn: .seconds(30),
            probeEvery: .seconds(3), noAnswerAfter: .seconds(5)
        )

        /// How often the account looks at the rule while it's watching.
        public var tick: Duration { min(.seconds(1), min(probeEvery, noPathGrace) / 3) }
    }

    /// What the account is doing; the rule switches only when it's signed in and settled, with downloads.
    public struct Situation: Equatable, Sendable {
        /// Signed in and online (`AccountModel.State.authenticated`, with a client).
        public var isOnline: Bool
        /// A sign-in, a server switch or a device approval in flight.
        public var isSigningIn: Bool
        /// This server has downloads: with none, offline mode would show nothing.
        public var hasDownloads: Bool
    }

    public typealias Instant = ContinuousClock.Instant

    public let timing: Timing
    /// The first failure since the last answer.
    public private(set) var firstFailure: Instant?
    /// Since when there's no network path at all.
    public private(set) var pathLostAt: Instant?
    /// When the app last came back online by itself (the hold).
    public private(set) var backOnlineAt: Instant?

    public init(timing: Timing = .standard) {
        self.timing = timing
    }

    /// The account asks the server and looks again while this is true.
    public var isWatching: Bool { firstFailure != nil || pathLostAt != nil }

    /// A request to the server failed for the network's sake (`isFailure`).
    public mutating func requestFailed(at time: Instant) {
        if firstFailure == nil { firstFailure = time }
    }

    /// The server answered (any HTTP status but a gateway's 502, 503 or 504): it's there. Clears
    /// everything but the hold.
    public mutating func serverAnswered(at time: Instant) {
        firstFailure = nil
        pathLostAt = nil
    }

    /// The phone's network path, as `NetworkMonitor` says.
    public mutating func pathChanged(hasPath: Bool, at time: Instant) {
        if hasPath {
            pathLostAt = nil
        } else if pathLostAt == nil {
            pathLostAt = time
        }
    }

    /// Offline mode went back online by itself: the hold starts.
    public mutating func cameBackOnline(at time: Instant) {
        firstFailure = nil
        backOnlineAt = time
    }

    /// A sign-in, another server, a sign-out or a switch to offline mode: the failures so far are no
    /// longer this connection's. The network path is the phone's, and stays.
    public mutating func startOver() {
        firstFailure = nil
        backOnlineAt = nil
    }

    /// Whether to switch to offline mode now.
    public func shouldSwitch(at now: Instant, _ situation: Situation) -> Bool {
        guard situation.isOnline, !situation.isSigningIn, situation.hasDownloads else { return false }
        if let pathLostAt, now - pathLostAt >= timing.noPathGrace { return true }
        guard let firstFailure, now - firstFailure >= timing.switchAfter else { return false }
        if let backOnlineAt, now - backOnlineAt < timing.holdAfterReturn { return false }
        return true
    }

    /// How a request to the server ended, as the rule weighs it.
    public enum Outcome: Equatable, Sendable {
        /// The server is there (`serverAnswered`).
        case answered
        /// The server isn't answering (`requestFailed`).
        case failed
        /// Says nothing either way: a cancel, a refused certificate.
        case neither
    }

    /// The one place a request's end is classified: an answer's HTTP `status` (no `error`), or the
    /// `error`. A gateway's 502, 503 and 504 mean the server behind it isn't answering: failures, exactly
    /// like the network's (`isFailure`). Every other status is an answer.
    public static func outcome(status: Int?, error: (any Error)?) -> Outcome {
        if let error { return isFailure(error) ? .failed : .neither }
        if let status, gatewayFailures.contains(status) { return .failed }
        return .answered
    }

    /// A gateway's "the server behind me didn't answer": bad gateway, unavailable, gateway timeout.
    public static let gatewayFailures: Set<Int> = [502, 503, 504]

    /// A request failed for the network's sake: no connection, timed out, connection lost, no network,
    /// the name not found, or a TLS handshake the gateway dropped; and a gateway's 502, 503 or 504 thrown
    /// as an error. Not a cancel, a refused certificate, a wrong password or any other answer of the
    /// server's (another HTTP status, a Subsonic error): it answered.
    public static func isFailure(_ error: any Error) -> Bool {
        if let error = error as? SubsonicError {
            if case .server(let status) = error { return gatewayFailures.contains(status) }
            return [.timedOut, .cannotConnect, .secureConnection].contains(error)
        }
        var next: NSError? = error as NSError
        var depth = 0
        while let current = next, depth < 4 {
            if current.domain == NSURLErrorDomain, failureCodes.contains(current.code) { return true }
            next = current.userInfo[NSUnderlyingErrorKey] as? NSError
            depth += 1
        }
        return false
    }

    private static let failureCodes = Set([
        URLError.Code.cannotConnectToHost, .cannotFindHost, .dnsLookupFailed, .timedOut, .networkConnectionLost,
        .notConnectedToInternet, .secureConnectionFailed, .internationalRoamingOff, .dataNotAllowed,
        .callIsActive, .cannotLoadFromNetwork,
    ].map(\.rawValue))
}
