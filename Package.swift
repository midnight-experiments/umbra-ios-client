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

// UmbraClient: UmbraDB's private-sync client library in Swift (the table layer, the record formats, the date map, the
// Merkle paths with the hash injected, the IPIR+SP sizes and the masks file), and its tests over UmbraDB's client
// vectors (`vendor/umbradb/test/private-sync/vectors/`). It depends on nothing else in this package.
package.products.append(.library(name: "UmbraClient", targets: ["UmbraClient"]))
package.targets.append(contentsOf: [
    .target(name: "UmbraClient"),
    .testTarget(name: "UmbraClientTests", dependencies: ["UmbraClient"]),
])

// `Frameworks/` is a build output and is not committed. In a checkout that has none, `UMBRA_WITHOUT_PS_CLIENT=1 swift test`
// leaves PsClient, its binary target and its tests out, so UmbraClient's tests run on a Mac with nothing built first
// (scripts/test-client.sh sets it when Frameworks/ is absent). It is an environment variable and not a look at the
// folder here, because SwiftPM caches a manifest's result by its text and the environment, not by the files it read.
import Foundation
if ProcessInfo.processInfo.environment["UMBRA_WITHOUT_PS_CLIENT"] == "1" {
    package.targets.removeAll { ["ps_clientFFI", "PsClient", "PsClientTests"].contains($0.name) }
    package.products.removeAll { $0.name == "PsClient" }
}
