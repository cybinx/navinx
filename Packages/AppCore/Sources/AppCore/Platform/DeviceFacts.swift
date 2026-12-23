import Foundation
#if os(iOS)
import UIKit
#endif

/// What the device says about itself to a server that approves devices (C45): its system, its model and a
/// first name for the device field (M2). The iPhone's words are as before; a Mac says "macOS" and its own.
public enum DeviceFacts {
    /// "iOS 27.2" or "macOS 26.1".
    public static var system: String {
        #if os(iOS)
        "iOS \(UIDevice.current.systemVersion)"
        #else
        let version = ProcessInfo.processInfo.operatingSystemVersion
        let patch = version.patchVersion == 0 ? "" : ".\(version.patchVersion)"
        return "macOS \(version.majorVersion).\(version.minorVersion)\(patch)"
        #endif
    }

    /// The device name field's first value. The iPhone: its model ("iPhone"), as iOS no longer gives apps the
    /// name. The Mac: "Mac" (M3), not the computer's name, which often holds the owner's own name and would go
    /// to the server unasked; the field stays editable.
    public static var defaultName: String {
        #if os(iOS)
        UIDevice.current.model
        #else
        "Mac"
        #endif
    }

    /// What a shared text calls this device ("this iPhone", "this Mac"): the one place a moved string says it (M3).
    public nonisolated static var shortName: String {
        #if os(iOS)
        "iPhone"
        #else
        "Mac"
        #endif
    }

    /// The verb a shared text uses for pressing something ("Tap Confirm", "Click Confirm", M6): "Tap" on the
    /// iPhone, "Click" on a Mac.
    public nonisolated static var pressVerb: String {
        #if os(iOS)
        "Tap"
        #else
        "Click"
        #endif
    }

    /// The hardware's model identifier: `iPhone18,1` (on the simulator, the one it stands in for), or a
    /// Mac's `hw.model` (`Mac16,1`).
    public static var machineModel: String {
        #if os(iOS)
        if let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] { return simulated }
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
        #else
        var size = 0
        guard sysctlbyname("hw.model", nil, &size, nil, 0) == 0, size > 0 else { return "Mac" }
        var bytes = [CChar](repeating: 0, count: size)
        guard sysctlbyname("hw.model", &bytes, &size, nil, 0) == 0 else { return "Mac" }
        return String(decoding: bytes.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        #endif
    }
}
