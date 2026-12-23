import Foundation
import os

/// What the player tells the system's log (N90): the audio session, the own engine's sound output, songs
/// that fail. Read on a phone with Console (subsystem the app's bundle ID, category `playback`) or in a
/// sysdiagnose. **Never a song's name, an address or a login:** error domains and codes, states and counts.
enum PlaybackLog {
    static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "navinx", category: "playback")

    /// An error as its domain and code (no description: a network error's can carry an address).
    nonisolated static func describe(_ error: any Error) -> String {
        let error = error as NSError
        return "\(error.domain) \(error.code)"
    }
}
