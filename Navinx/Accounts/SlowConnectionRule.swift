import Foundation
import PlaybackKit
import UIKit

/// A short notice when the connection is slow (C76, D255): a streamed song waiting too long for its sound,
/// or a request to the server answered late. This is only the decision: it's fed the player's waits and the
/// requests' answers, each with its time, and answers whether to show the toast now. No clock inside it;
/// `SlowConnectionWatch` feeds it and shows the toast.
nonisolated struct SlowConnectionRule: Equatable, Sendable {
    /// Every number of the rule, in one place.
    struct Timing: Equatable, Sendable {
        /// A song that had made sound, buffering this long: slow.
        var stallAfter: Duration
        /// A song loading this long without sound: slow.
        var startAfter: Duration
        /// A request answered after more than this: slow. (One with no answer is C73's: a failure.)
        var answerAfter: Duration
        /// Once shown, not again for this long.
        var showEvery: Duration
        /// After a switch to offline mode (which has its own toast, C73), quiet for this long.
        var quietAfterOffline: Duration

        static let standard = Timing(
            stallAfter: .seconds(3), startAfter: .seconds(5), answerAfter: .seconds(5),
            showEvery: .seconds(10 * 60), quietAfterOffline: .seconds(30)
        )

        func limit(for wait: AudioWait) -> Duration {
            switch wait {
            case .start: startAfter
            case .stall: stallAfter
            }
        }
    }

    typealias Instant = ContinuousClock.Instant

    /// What the app is doing; the rule shows the toast only when it's signed in and settled, on the phone.
    struct Situation: Equatable, Sendable {
        /// Signed in and online (`AccountModel.State.authenticated`, with a client): not offline mode.
        var isOnline: Bool
        /// A sign-in, a server switch or a device approval in flight.
        var isSigningIn: Bool
        /// C73's rule is counting a failure that may end in offline mode: that has its own toast.
        var isServerFailing: Bool
        /// The phone has a network path.
        var hasNetwork: Bool
        /// The phone's window is open in front: the toast needs it (nothing in the car, nothing with no window).
        var hasWindow: Bool
        /// The last switch to offline mode.
        var offlineSince: Instant?
        /// When the phone's window last came to the front: a request sent before it may have waited out a
        /// suspended app, so its answer says nothing about the connection.
        var windowSince: Instant?
    }

    /// The player's wait for sound, for a streamed song.
    struct Wait: Equatable, Sendable {
        let kind: AudioWait
        let since: Instant
    }

    /// A request answered late: when it was sent, and when the answer came.
    struct SlowAnswer: Equatable, Sendable {
        let sent: Instant
        let at: Instant
    }

    let timing: Timing
    /// The player's wait now, if it's a streamed song's (a downloaded song's isn't the network's).
    private(set) var wait: Wait?
    /// A slow answer just came, weighed once by the next `showNow`.
    private(set) var slowAnswer: SlowAnswer?
    /// When the toast was last shown.
    private(set) var lastShown: Instant?

    init(timing: Timing = .standard) {
        self.timing = timing
    }

    /// A request to the server was answered `after` this long.
    mutating func requestAnswered(after: Duration, at time: Instant) {
        if after > timing.answerAfter { slowAnswer = SlowAnswer(sent: time - after, at: time) }
    }

    /// The player began waiting for sound.
    mutating func waitBegan(_ kind: AudioWait, isStreamed: Bool, at time: Instant) {
        wait = isStreamed ? Wait(kind: kind, since: time) : nil
    }

    /// The sound came, or the wait ended otherwise.
    mutating func waitEnded() {
        wait = nil
    }

    /// When the wait now becomes slow: the time to look again.
    var waitDue: Instant? {
        wait.map { $0.since + timing.limit(for: $0.kind) }
    }

    /// Whether to show the toast now. A slow answer counts only now, as it comes; a wait for as long as it
    /// lasts. Shown, it's not shown again for `showEvery`.
    mutating func showNow(at now: Instant, _ situation: Situation) -> Bool {
        let answeredSlowly = slowAnswer.map { answer in
            situation.windowSince.map { answer.sent >= $0 } ?? true
        } ?? false
        slowAnswer = nil
        let waitedTooLong = waitDue.map { now >= $0 } ?? false
        guard answeredSlowly || waitedTooLong, mayShow(at: now, situation) else { return false }
        lastShown = now
        return true
    }

    private func mayShow(at now: Instant, _ situation: Situation) -> Bool {
        guard situation.isOnline, !situation.isSigningIn, !situation.isServerFailing, situation.hasNetwork,
              situation.hasWindow else { return false }
        if let offlineSince = situation.offlineSince, now - offlineSince < timing.quietAfterOffline { return false }
        if let lastShown, now - lastShown < timing.showEvery { return false }
        return true
    }
}

/// Feeds `SlowConnectionRule` from the account's requests and the player's waits, and shows its toast
/// (C76). Wired in `NavinxApp.init`.
@MainActor
final class SlowConnectionWatch {
    /// The toast, as told to the owner (D255).
    static let message = "Slow connection. Music may take longer to load."
    static let symbol = "wifi.exclamationmark"

    private var rule: SlowConnectionRule
    private let situation: @MainActor () -> SlowConnectionRule.Situation
    private let show: @MainActor () -> Void
    /// The look at a wait once it's due.
    private var waitLook: Task<Void, Never>?
    /// When the phone's window last came to the front (`Situation.windowSince`).
    private(set) var windowSince: ContinuousClock.Instant?
    private var activation: (any NSObjectProtocol)?
    /// The time, for the tests.
    var clock: () -> ContinuousClock.Instant = { .now }

    init(
        timing: SlowConnectionRule.Timing = .standard,
        situation: @escaping @MainActor () -> SlowConnectionRule.Situation,
        show: @escaping @MainActor () -> Void
    ) {
        rule = SlowConnectionRule(timing: timing)
        self.situation = situation
        self.show = show
        activation = NotificationCenter.default.addObserver(
            forName: UIScene.didActivateNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard note.object is UIWindowScene else { return }
            let time = ContinuousClock.now
            MainActor.assumeIsolated { self?.windowSince = time }
        }
    }

    /// `AccountModel.onAnswered`.
    func requestAnswered(after: Duration, at time: ContinuousClock.Instant) {
        rule.requestAnswered(after: after, at: time)
        look(at: time)
    }

    /// `PlayerModel.onAudioWait`.
    func audioWait(_ event: AudioWaitEvent) {
        waitLook?.cancel()
        waitLook = nil
        switch event {
        case .began(let kind, let isStreamed):
            rule.waitBegan(kind, isStreamed: isStreamed, at: clock())
            guard let due = rule.waitDue else { return }
            waitLook = Task { [weak self] in
                try? await Task.sleep(until: due, clock: .continuous)
                guard !Task.isCancelled, let self else { return }
                self.waitLook = nil
                self.look(at: self.clock())
            }
        case .ended:
            rule.waitEnded()
        }
    }

    private func look(at time: ContinuousClock.Instant) {
        var situation = self.situation()
        situation.windowSince = windowSince
        if rule.showNow(at: time, situation) { show() }
    }

    /// The app's situation: the account, the network and the phone's window.
    static func situation(account: AccountModel, network: NetworkMonitor) -> SlowConnectionRule.Situation {
        SlowConnectionRule.Situation(
            isOnline: account.state == .authenticated && account.client != nil,
            isSigningIn: account.isSigningIn,
            isServerFailing: account.isServerFailing,
            hasNetwork: network.isConnected,
            hasWindow: UIApplication.shared.connectedScenes.contains {
                ($0 as? UIWindowScene)?.activationState == .foregroundActive
            },
            offlineSince: account.offlineSince,
            windowSince: nil
        )
    }
}
