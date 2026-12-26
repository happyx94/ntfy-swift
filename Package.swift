// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ntfy-swift",
    platforms: [.macOS(.v13), .iOS(.v16), .tvOS(.v16), .watchOS(.v9), .visionOS(.v1)],
    products: [
        .library(name: "Ntfy", targets: ["Ntfy"]),
    ],
    targets: [
        .target(name: "Ntfy"),
        .testTarget(name: "NtfyTests", dependencies: ["Ntfy"]),
    ],
    swiftLanguageModes: [.v6]
)
