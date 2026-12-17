// swift-tools-version: 6.0
import PackageDescription

// The link with the computer. No Apple frameworks here: it builds and tests on Linux too.
let package = Package(
    name: "LinkCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "LinkCore", targets: ["LinkCore"])],
    targets: [
        .target(name: "LinkCore"),
        .testTarget(name: "LinkCoreTests", dependencies: ["LinkCore"]),
    ],
    swiftLanguageModes: [.v5]
)
