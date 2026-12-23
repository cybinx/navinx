// swift-tools-version: 6.2
import PackageDescription

// The import (C75): what was read from Apple Music or Spotify's files, the readers of those files
// (Spotify's JSON, playlist CSVs, a ZIP), the matching and the write plan, and the Spotify sign-in and
// its reader (through a transport the app gives, straight to Spotify; never to a server). Logic only, on
// the phone. It depends on no other package.
let package = Package(
    name: "ImportKit",
    platforms: [.iOS("26.1"), .macOS("26.0")],
    products: [
        .library(name: "ImportKit", targets: ["ImportKit"]),
    ],
    targets: [
        .target(name: "ImportKit"),
        .testTarget(name: "ImportKitTests", dependencies: ["ImportKit"]),
    ]
)
