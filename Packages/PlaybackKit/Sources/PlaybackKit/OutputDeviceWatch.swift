// The Mac's stand-in for the iPhone's route change (M1).
#if os(macOS)
import CoreAudio
import Foundation

/// Tells when the sound's output went away on a Mac: the system's default output device changed because
/// the one in use is gone (AirPods disconnected, a USB interface unplugged, headphones out of the jack on
/// an Apple silicon Mac, where they are a device of their own), or an Intel Mac's jack lost its headphones
/// (a data source on one device). A device picked by hand in Control Center or the Sound menu leaves the
/// old one in place, so that doesn't count, as on the iPhone, where only the old device going does.
/// An AirPlay speaker is a device only while it's the Mac's output, so moving on from one takes it away
/// too: a change to an AirPlay speaker is always someone's choice and never counts (D421).
@MainActor
final class OutputDeviceWatch {
    var onOutputLost: (@MainActor () -> Void)?
    private var currentDevice: AudioObjectID = 0
    private var defaultListener: AudioObjectPropertyListenerBlock?
    private var sourceListener: AudioObjectPropertyListenerBlock?
    private var lastSource: UInt32?

    func start() {
        guard defaultListener == nil else { return }
        currentDevice = Self.defaultOutput() ?? 0
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor in self?.defaultChanged() }
        }
        defaultListener = block
        var address = Self.defaultOutputAddress
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, block)
        watchSource(of: currentDevice)
    }

    func stop() {
        if let defaultListener {
            var address = Self.defaultOutputAddress
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, defaultListener)
        }
        defaultListener = nil
        unwatchSource(of: currentDevice)
    }

    private func defaultChanged() {
        let old = currentDevice
        let new = Self.defaultOutput() ?? 0
        guard new != old else { return }
        unwatchSource(of: old)
        currentDevice = new
        watchSource(of: new)
        let isOldHere = old == 0 || Self.allDevices().contains(old)
        let isLost = Self.isLost(isOldHere: isOldHere, newTransport: Self.transport(of: new))
        PlaybackLog.log.notice("output: another device (AirPlay \(Self.transport(of: new) == kAudioDeviceTransportTypeAirPlay, privacy: .public)), the old one \(isOldHere ? "still here" : "gone", privacy: .public)\(isLost ? "; pausing" : "", privacy: .public)")
        if isLost { onOutputLost?() }
    }

    private func watchSource(of device: AudioObjectID) {
        var address = Self.dataSourceAddress
        guard device != 0, AudioObjectHasProperty(device, &address) else { return }
        lastSource = Self.dataSource(of: device)
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor in self?.sourceChanged() }
        }
        sourceListener = block
        AudioObjectAddPropertyListenerBlock(device, &address, .main, block)
    }

    private func unwatchSource(of device: AudioObjectID) {
        guard device != 0, let sourceListener else { return }
        var address = Self.dataSourceAddress
        AudioObjectRemovePropertyListenerBlock(device, &address, .main, sourceListener)
        self.sourceListener = nil
        lastSource = nil
    }

    private func sourceChanged() {
        let source = Self.dataSource(of: currentDevice)
        defer { lastSource = source }
        // Headphones ('hdpn') to anything else: the plug came out.
        if lastSource == Self.headphones, source != lastSource { onOutputLost?() }
    }

    /// Whether a new default output means the old one was lost, and the song must pause.
    nonisolated static func isLost(isOldHere: Bool, newTransport: UInt32?) -> Bool {
        !isOldHere && newTransport != kAudioDeviceTransportTypeAirPlay
    }

    // MARK: Reading CoreAudio

    nonisolated static func transport(of device: AudioObjectID) -> UInt32? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr ? value : nil
    }

    nonisolated static let headphones = fourCharacterCode("hdpn")

    nonisolated static func fourCharacterCode(_ text: String) -> UInt32 {
        text.utf8.reduce(0) { $0 << 8 | UInt32($1) }
    }

    private nonisolated static let defaultOutputAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultOutputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )

    private nonisolated static let dataSourceAddress = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyDataSource,
        mScope: kAudioDevicePropertyScopeOutput,
        mElement: kAudioObjectPropertyElementMain
    )

    nonisolated static func defaultOutput() -> AudioObjectID? {
        var address = defaultOutputAddress
        var device = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
        return status == noErr ? device : nil
    }

    nonisolated static func allDevices() -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return [] }
        var devices = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &devices) == noErr else { return [] }
        return devices
    }

    nonisolated static func dataSource(of device: AudioObjectID) -> UInt32? {
        var address = dataSourceAddress
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr ? value : nil
    }
}
#endif
