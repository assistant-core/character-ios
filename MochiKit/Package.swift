// swift-tools-version: 6.2
import PackageDescription

/// Platform-neutral core of the Mochi app: the public voice protocol, lip-sync
/// analysis, the character's procedural behavior, the echo gate and the
/// playback ring. No UIKit, AVFoundation or Metal, so it tests on macOS.
let package = Package(
    name: "MochiKit",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [
        .library(name: "MochiKit", targets: ["MochiKit"]),
    ],
    targets: [
        .target(name: "MochiKit"),
        .testTarget(name: "MochiKitTests", dependencies: ["MochiKit"]),
    ]
)
