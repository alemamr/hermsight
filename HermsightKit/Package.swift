// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "HermsightKit",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [.library(name: "HermsightKit", targets: ["HermsightKit"])],
    targets: [
        .target(name: "HermsightKit", swiftSettings: [.swiftLanguageMode(.v6)]),
        .testTarget(name: "HermsightKitTests", dependencies: ["HermsightKit"]),
    ]
)
