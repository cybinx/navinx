import AppCore
import AppKit
import CoreAudio
import SwiftUI

/// The Mac's AirPlay button (M22, D420): opens System Settings › Sound at its outputs, where macOS lists the AirPlay
/// speakers; the one picked there becomes the Mac's output, and the song follows it. Accented while the Mac plays
/// to an AirPlay speaker.
///
/// It isn't `AVRoutePickerView` (the iPhone's), because on the Mac that routes an `AVPlayer` only: Navinx's own engine
/// plays through a sample-buffer renderer, which Apple's picker routes on iOS and tvOS alone. Nor a list of the
/// app's own: Core Audio knows an AirPlay speaker only once the system has connected to it.
struct SoundOutputButton: View {
    var side: CGFloat = 22
    var iconSize: CGFloat = 14
    var color: Color = .secondary
    @State private var isOnAirPlay = false

    private static let soundSettings = URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension?output")!

    var body: some View {
        Button {
            NSWorkspace.shared.open(Self.soundSettings)
        } label: {
            Image(systemName: "airplay.audio")
                .font(.system(size: iconSize))
                .foregroundStyle(isOnAirPlay ? Palette.accent : color)
                .frame(width: side, height: side)
                .contentShape(.rect)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("AirPlay")
        .accessibilityValue(isOnAirPlay ? "On" : "Off")
        .help("AirPlay: opens Sound settings")
        .task {
            for await isOn in SystemOutput.airPlayStates() { isOnAirPlay = isOn }
        }
    }
}

/// Whether the Mac's output is an AirPlay speaker, now and at every change.
nonisolated enum SystemOutput {
    static func airPlayStates() -> AsyncStream<Bool> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let listener = Listener { continuation.yield(isAirPlay()) }
            continuation.onTermination = { _ in listener.stop() }
            continuation.yield(isAirPlay())
        }
    }

    static func isAirPlay() -> Bool {
        let device = read(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice)
        return device.flatMap { read($0, kAudioDevicePropertyTransportType) } == kAudioDeviceTransportTypeAirPlay
    }

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain
        )
    }

    private static func read(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
        var address = address(selector)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr ? value : nil
    }

    /// Core Audio's block listener on the default output; the same block must be handed back to stop it.
    private nonisolated final class Listener: @unchecked Sendable {
        private let queue = DispatchQueue(label: "SystemOutput")
        private let block: AudioObjectPropertyListenerBlock

        init(onChange: @escaping @Sendable () -> Void) {
            block = { _, _ in onChange() }
            var address = SystemOutput.address(kAudioHardwarePropertyDefaultOutputDevice)
            AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, queue, block)
        }

        func stop() {
            var address = SystemOutput.address(kAudioHardwarePropertyDefaultOutputDevice)
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, queue, block)
        }
    }
}
