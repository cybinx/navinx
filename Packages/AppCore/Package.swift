// swift-tools-version: 6.2
import PackageDescription

// The app's model layer (M2, D311): the accounts, the library and its sync, downloads, the server's tab
// host, imports' models, settings stores, the intents' services and the launch wiring (`AppModels`), shared
// by the iPhone app and the Mac app. No views: each app keeps its own. Main-actor by default, as the app
// targets are, so the code that moved here compiles as it did there.
let shared: [SwiftSetting] = [
    .defaultIsolation(MainActor.self),
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableUpcomingFeature("InferIsolatedConformances"),
    .enableUpcomingFeature("MemberImportVisibility"),
]

let package = Package(
    name: "AppCore",
    platforms: [.iOS("26.1"), .macOS("26.0")],
    products: [
        .library(name: "AppCore", targets: ["AppCore"]),
    ],
    dependencies: [
        .package(path: "../SubsonicKit"),
        .package(path: "../PlaybackKit"),
        .package(path: "../HubKit"),
        .package(path: "../SharedKit"),
        .package(path: "../Lyrics"),
        .package(path: "../DeviceIdentity"),
        .package(path: "../ImportKit"),
    ],
    targets: [
        .target(
            name: "AppCore",
            dependencies: ["SubsonicKit", "PlaybackKit", "HubKit", "SharedKit", "Lyrics", "DeviceIdentity", "ImportKit"],
            swiftSettings: shared
        ),
        .testTarget(
            name: "AppCoreTests",
            dependencies: ["AppCore", "SubsonicKit", "PlaybackKit", "HubKit", "SharedKit", "Lyrics", "DeviceIdentity", "ImportKit"],
            swiftSettings: shared
        ),
    ]
)
