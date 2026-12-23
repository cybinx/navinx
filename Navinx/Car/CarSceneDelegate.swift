import CarPlay
import os
import UIKit

/// The car's comings and goings, for the log (N90): Console, the app's bundle ID, category `car`.
let carLog = Logger(subsystem: "com.cybinx.navinx.app", category: "car")

/// The car's scene (C71): named for the car's role in `Config/Navinx-Info.plist` and answered for it by
/// `AppDelegate`'s `configurationForConnecting`. The car can connect with no window, and can start the app:
/// nothing here assumes a window. The screens (`CarScreens`) live from connect to disconnect, with the
/// interface controller and a new stream of the content's changes each time.
final class CarSceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
    private var screens: CarScreens?

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didConnect interfaceController: CPInterfaceController
    ) {
        screens?.stop()
        // N90: whether the car started the app with no window, and where the account stood.
        let hasWindow = UIApplication.shared.connectedScenes.contains { $0 is UIWindowScene }
        let state = CarContentHost.live.map { String(describing: $0.state) } ?? "no content"
        carLog.notice("car connected (window \(hasWindow, privacy: .public); \(state, privacy: .public))")
        guard let content = CarContentHost.live else {
            // No content (a Release build before the join): an empty list, and nothing kept.
            interfaceController.setRootTemplate(CPListTemplate(title: nil, sections: []), animated: false) { _, _ in }
            screens = nil
            return
        }
        let screens = CarScreens(interface: interfaceController, content: content)
        self.screens = screens
        screens.start()
    }

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didDisconnectInterfaceController interfaceController: CPInterfaceController
    ) {
        carLog.notice("car disconnected")
        screens?.stop()
        screens = nil
    }
}
