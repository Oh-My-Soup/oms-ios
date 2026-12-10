// swift-tools-version:5.10
import PackageDescription

// The collab v5 client: links, encryption, frames and session state. No UIKit/SwiftUI, so it
// builds and tests on Linux too (`swift test`), where swift-crypto stands in for CryptoKit.
let package = Package(
    name: "OmsProtocol",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "OmsProtocol", targets: ["OmsProtocol"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-crypto.git", "3.0.0"..<"5.0.0"),
    ],
    targets: [
        .target(
            name: "OmsProtocol",
            dependencies: [
                .product(name: "Crypto", package: "swift-crypto", condition: .when(platforms: [.linux])),
            ]
        ),
        .testTarget(
            name: "OmsProtocolTests",
            dependencies: ["OmsProtocol"],
            resources: [.copy("Resources/collab-vectors.txt")]
        ),
    ]
)
