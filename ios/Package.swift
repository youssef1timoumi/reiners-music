// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "YTMPhone",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        // xtool packs the one library product as the app.
        .library(name: "YTMPhone", targets: ["YTMPhone"]),
    ],
    dependencies: [.package(path: "LinkCore")],
    targets: [
        .target(name: "YTMPhone", dependencies: ["LinkCore"]),
    ],
    swiftLanguageModes: [.v5]
)
