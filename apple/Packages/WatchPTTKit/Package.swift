// swift-tools-version: 6.0
//
// WatchPTTKit: platform independent core of the Watch-PTT Apple apps.
//   - protocol models (docs/PROTOCOL.md, protocol version 1)
//   - audio frame codec + AES-256-GCM (CryptoKit on Apple platforms,
//     swift-crypto's `Crypto` module on Linux where CryptoKit is unavailable)
//   - REST client, HTTPS fallback record framing
//   - radio session state machine, jitter buffer and mixer
//
// Builds and tests on Linux (`swift test`) and on Apple platforms.
import PackageDescription

let package = Package(
    name: "WatchPTTKit",
    platforms: [
        .iOS("26.0"),
        .watchOS("26.0"),
        .macOS("15.0"),
    ],
    products: [
        .library(name: "WatchPTTKit", targets: ["WatchPTTKit"]),
    ],
    dependencies: [
        // Only linked on Linux (see the target condition below); Apple
        // platforms use CryptoKit. SwiftPM still resolves it everywhere.
        .package(url: "https://github.com/apple/swift-crypto.git", "3.0.0"..<"6.0.0"),
    ],
    targets: [
        .target(
            name: "WatchPTTKit",
            dependencies: [
                .product(name: "Crypto", package: "swift-crypto", condition: .when(platforms: [.linux])),
            ]
        ),
        .testTarget(
            name: "WatchPTTKitTests",
            dependencies: ["WatchPTTKit"]
        ),
    ]
)
