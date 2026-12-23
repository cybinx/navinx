import DeviceIdentity
import Foundation
import SubsonicKit

/// Where the server requests' outcomes go (C73): the account, once it exists.
public final class ServerAnswerSink: Sendable {
    public weak var account: AccountModel?

    /// From any thread: on to the account, with the time it happened. An answer gives its HTTP `status`
    /// (`failure` nil); a failed request its error (`status` nil). `ServerDropRule.outcome` weighs them.
    /// `startedAt`: when the request was sent, where known (the account's own transport; C76).
    public nonisolated func report(
        _ url: URL, status: Int? = nil, startedAt: ContinuousClock.Instant? = nil, failure: (any Error)?
    ) {
        let time = ContinuousClock.now
        Task { @MainActor in
            self.account?.serverRequestEnded(url, status: status, failure: failure, startedAt: startedAt, at: time)
        }
    }
}

/// The account's transport, telling the account how every request to the server ended (C73): from one
/// place, not page by page. A request still unanswered after `noAnswerAfter` is told as timed out then,
/// and carries on. A sign-in check's own sessions (`using`) aren't watched: a sign-in never switches.
public nonisolated struct WatchedTransport: HTTPTransport, Sendable {
    public let base: any HTTPTransport
    public let sink: ServerAnswerSink
    public let noAnswerAfter: Duration

    public func get(_ url: URL, timeout: TimeInterval) async throws -> (Data, HTTPURLResponse) {
        try await watched(url) { try await base.get(url, timeout: timeout) }
    }

    public func post(_ url: URL, timeout: TimeInterval) async throws -> (Data, HTTPURLResponse) {
        try await watched(url) { try await base.post(url, timeout: timeout) }
    }

    public func using(_ sessions: LoginSessions) -> any HTTPTransport {
        base.using(sessions)
    }

    private func watched(
        _ url: URL, _ send: () async throws -> (Data, HTTPURLResponse)
    ) async throws -> (Data, HTTPURLResponse) {
        let (sink, wait) = (sink, noAnswerAfter)
        let sent = ContinuousClock.now
        let late = Task {
            try await Task.sleep(for: wait)
            sink.report(url, failure: URLError(.timedOut))
        }
        defer { late.cancel() }
        do {
            let answer = try await send()
            sink.report(url, status: answer.1.statusCode, startedAt: sent, failure: nil)
            return answer
        } catch {
            sink.report(url, failure: error)
            throw error
        }
    }
}
