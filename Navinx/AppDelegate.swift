import AppCore
import UIKit

/// Hands iOS's background-session relaunch to the downloader.
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        guard identifier == BackgroundDownloader.identifier else {
            completionHandler()
            return
        }
        BackgroundDownloader.shared.handleEvents(completion: completionHandler)
    }
}
