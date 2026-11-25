// swift-tools-version:5.9
// The IPIR+SP client for iOS: ps-client's static library (XCFramework) and its UniFFI Swift bindings.
// Run on the simulator: scripts/test.sh (builds and copies Frameworks/ and Sources/PsClient/ps_client.swift first).
import PackageDescription

let package = Package(
    name: "PsClient",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [.library(name: "PsClient", targets: ["PsClient"])],
    targets: [
        .binaryTarget(name: "ps_clientFFI", path: "Frameworks/ps_clientFFI.xcframework"),
        .target(name: "PsClient", dependencies: ["ps_clientFFI"]),
        .testTarget(name: "PsClientTests", dependencies: ["PsClient"]),
    ]
)
