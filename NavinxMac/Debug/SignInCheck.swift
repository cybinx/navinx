#if DEBUG
import AppCore
import Foundation
import PlaybackKit

/// M3's one check of the shell signed in (debug builds only): `-SignInCheck` reads a login (`{"url", "username",
/// "password"}`, the live tests' JSON) from its standard input (no file is kept), signs in as the person at the
/// sign-in screen would, and prints `SignInCheck` lines: the outcome, whether the server asks for device approval (then it stops there), the playlists' count, whether the server's tab came,
/// and whether a restored queue shows and plays (5 s, then paused). Never a name, address or password.
enum SignInCheck {
    static var isAsked: Bool { ProcessInfo.processInfo.arguments.contains("-SignInCheck") }

    private struct Login: Decodable {
        let url: String
        let username: String
        let password: String
    }

    static func runIfAsked(models: AppModels, openAccount: OpenAccount) {
        guard isAsked else { return }
        Task { await run(models: models, openAccount: openAccount) }
    }

    private static func report(_ line: String) {
        print("SignInCheck \(line)")
        fflush(stdout)
    }

    private static func run(models: AppModels, openAccount: OpenAccount) async {
        // Read off the main thread: the script closes the input once the login is written.
        let data = await Task.detached { FileHandle.standardInput.readDataToEndOfFile() }.value
        guard let login = try? JSONDecoder().decode(Login.self, from: data) else {
            report("no login given")
            return
        }
        let account = models.account
        while account.state == .unknown { try? await Task.sleep(for: .milliseconds(200)) }
        if account.state == .authenticated {
            report("already signed in")
        } else {
            let outcome = await account.signIn(
                serverURL: login.url, username: login.username, password: login.password,
                sendsPlainPassword: false, profileName: nil
            )
            switch outcome {
            case .done: report("sign-in done")
            case .superseded: report("sign-in superseded")
            case .failed(let message):
                let host = URL(string: login.url)?.host() ?? "\u{0}"
                report("sign-in failed: \(message.replacingOccurrences(of: host, with: "<navidrome-host>"))")
                return
            }
        }
        if account.approval != nil {
            report("device approval asked: stopping at its screen")
            return
        }
        report("state \(account.state == .authenticated ? "authenticated" : "other")")
        // The window's library and server tab (made with the signed-in window).
        var playlists = 0
        for _ in 0..<60 {
            playlists = openAccount.library?.playlists.count ?? 0
            if playlists > 0 { break }
            try? await Task.sleep(for: .milliseconds(500))
        }
        report("playlists in the sidebar: \(playlists)")
        report("server tab shown: \(openAccount.hub?.isShown == true ? "yes" : "no")")
        let player = models.player
        for _ in 0..<20 where player.currentSong == nil { try? await Task.sleep(for: .milliseconds(500)) }
        guard player.currentSong != nil else {
            report("restored queue: none (the bar stays hidden)")
            return
        }
        report("restored queue: \(player.queue.count) songs, the bar shows its song")
        let start = player.playbackTime
        player.play()
        try? await Task.sleep(for: .seconds(5))
        let moved = player.playbackTime - start
        report("plays: \(player.isPlaying ? "yes" : "no"), moved \(String(format: "%.1f", moved)) s")
        player.pause()
    }
}
#endif
