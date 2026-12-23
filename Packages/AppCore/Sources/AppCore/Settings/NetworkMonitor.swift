import Foundation
import Network
import PlaybackKit

/// Whether the phone is on mobile data, for the streaming quality (C11). Mobile data means a path
/// over the cellular radio without Wi-Fi; anything else (Wi-Fi, a cable) counts as Wi-Fi. Flutter
/// counted every connection without Wi-Fi as mobile.
@Observable
public final class NetworkMonitor {
    public private(set) var isOnMobileData = false
    /// Whether there's a network path at all (C27: the server's tab is asked again when it comes back).
    public private(set) var isConnected = true
    /// Called on the main actor when `isOnMobileData` changes.
    @ObservationIgnored public var onChange: (() -> Void)?
    /// Called on the main actor when the path changes while there's a network (another Wi-Fi, or
    /// mobile data, or back after none): fresh connections, the server's LAN address tried again, and a
    /// song that failed for the network's sake loaded again (C68). Not for the first path, at launch.
    @ObservationIgnored public var onPathChange: (() -> Void)?
    /// Called on the main actor when `isConnected` changes: no network path at all, or one again (C73).
    @ObservationIgnored public var onConnectedChange: ((Bool) -> Void)?
    @ObservationIgnored private var hasSeenPath = false
    /// Smart Downloads may run (C37): a path is known and it's Wi-Fi or a cable, not mobile data, Low
    /// Data Mode or a personal hotspot (expensive). False until the first path, so nothing starts on
    /// mobile data in the moment before it's known.
    public private(set) var allowsAutomaticDownloads = false
    /// Called on the main actor when `allowsAutomaticDownloads` changes.
    @ObservationIgnored public var onAutomaticDownloadsChange: (() -> Void)?
    /// What the own engine's fetching ahead weighs (N89, D368): the path's Low Data Mode and link quality,
    /// and Low Power Mode.
    @ObservationIgnored public private(set) var preloadNetwork = PreloadNetwork.offline
    /// Called on the main actor when `preloadNetwork` changes.
    @ObservationIgnored public var onPreloadNetworkChange: (() -> Void)?
    @ObservationIgnored private var lastPath: (connected: Bool, automatic: Bool, constrained: Bool, minimal: Bool)?
    @ObservationIgnored private var powerWatch: (any NSObjectProtocol)?

    @ObservationIgnored private let monitor = NWPathMonitor()

    public init() {}

    public func start() {
        monitor.pathUpdateHandler = { [weak self] path in
            let mobile = path.usesInterfaceType(.cellular) && !path.usesInterfaceType(.wifi)
            let connected = path.status == .satisfied
            let automatic = connected && !mobile && !path.isConstrained && !path.isExpensive
            let constrained = path.isConstrained
            let minimal = path.linkQuality == .minimal
            Task { @MainActor in
                self?.lastPath = (connected, automatic, constrained, minimal)
                self?.updatePreloadNetwork()
                self?.update(mobile)
                self?.updateAutomatic(automatic)
                if let self, self.isConnected != connected {
                    self.isConnected = connected
                    self.onConnectedChange?(connected)
                }
                self?.pathChanged(connected: connected)
            }
        }
        monitor.start(queue: DispatchQueue(label: "NetworkMonitor"))
        powerWatch = NotificationCenter.default.addObserver(
            forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.updatePreloadNetwork() }
        }
    }

    private func updatePreloadNetwork() {
        guard let path = lastPath else { return }
        let fresh = PreloadNetwork(
            isConnected: path.connected, isUnmetered: path.automatic, isConstrained: path.constrained,
            isLowPower: ProcessInfo.processInfo.isLowPowerModeEnabled, isLinkMinimal: path.minimal
        )
        guard fresh != preloadNetwork else { return }
        preloadNetwork = fresh
        onPreloadNetworkChange?()
    }

    private func pathChanged(connected: Bool) {
        let isFirst = !hasSeenPath
        hasSeenPath = true
        if connected, !isFirst { onPathChange?() }
    }

    private func updateAutomatic(_ allowed: Bool) {
        guard allowed != allowsAutomaticDownloads else { return }
        allowsAutomaticDownloads = allowed
        onAutomaticDownloadsChange?()
    }

    private func update(_ mobile: Bool) {
        guard mobile != isOnMobileData else { return }
        isOnMobileData = mobile
        onChange?()
    }
}
