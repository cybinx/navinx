import Foundation
import ImportKit
import Observation

/// The sign-in and the reading, off the view: the access token in memory only, the refresh token kept
/// (`SpotifyLinkStore`) as Spotify gives it. Cancel drops everything read.
@Observable
public final class SpotifyImportModel {
    public init() {}

    public enum Phase: Equatable {
        case idle, signingIn, reading, done, empty
        case failed(SpotifyFailure)
    }

    public private(set) var phase = Phase.idle
    public private(set) var count = 0
    @ObservationIgnored private var task: Task<Void, Never>?

    /// Signs in when nothing is kept for this server and key (or `fresh`), then reads. `authenticate`
    /// shows the sign-in sheet and gives back Spotify's redirect, nil when the person closed it.
    public func start(
        clientID: String, profile: ServerProfile?, fresh: Bool,
        authenticate: @escaping @MainActor (SpotifySignIn) async throws -> URL?,
        onRead: @escaping @MainActor (ImportedLibrary) -> Void,
        onCancel: @escaping @MainActor () -> Void
    ) {
        task?.cancel()
        count = 0
        guard let profile else {
            phase = .failed(.failed)
            return
        }
        let store = SpotifyLinkStore()
        if fresh { store.remove(profile.id) }
        let kept = store.refreshToken(for: profile, clientID: clientID)
        let network = SpotifyNetwork()
        let access = SpotifyAccess(clientID: clientID, refreshToken: kept, transport: network) { token in
            Task { @MainActor in store.keep(token, for: profile, clientID: clientID) }
        }
        phase = kept == nil ? .signingIn : .reading
        task = Task {
            do {
                if kept == nil {
                    let signIn = SpotifySignIn(clientID: clientID)
                    guard let callback = try await authenticate(signIn) else {
                        phase = .idle
                        onCancel()
                        return
                    }
                    switch signIn.callback(callback) {
                    case .code(let code): try await access.signIn(signIn, code: code)
                    case .cancelled:
                        phase = .idle
                        onCancel()
                        return
                    case .accountRefused: throw SpotifyFailure.accountRefused
                    case .keyRefused: throw SpotifyFailure.keyRefused
                    case .failed: throw SpotifyFailure.failed
                    }
                }
                phase = .reading
                let library = try await SpotifyAccountReader(access: access, transport: network).read { found in
                    Task { @MainActor [weak self] in self?.count = found }
                }
                try Task.checkCancellation()
                if library.isEmpty, library.unreadPlaylists.isEmpty, library.playlistsFailed == 0 {
                    phase = .empty
                } else {
                    phase = .done
                    onRead(library)
                }
            } catch is CancellationError {
                phase = .idle
            } catch let failure as SpotifyFailure {
                // A key or an account Spotify refuses, or a sign-in it no longer takes: nothing kept.
                if failure != .failed { store.remove(profile.id) }
                phase = .failed(failure)
            } catch {
                phase = .failed(.failed)
            }
        }
    }

    /// Stops at once; what was read is dropped.
    public func cancel() {
        task?.cancel()
        task = nil
        phase = .idle
        count = 0
    }

    #if DEBUG
    public func show(_ phase: Phase) {
        self.phase = phase
        if phase == .reading { count = 128 }
    }
    #endif
}
