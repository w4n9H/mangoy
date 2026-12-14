// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "MangoYCore",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "MangoYCore", targets: ["MangoYCore"])
    ],
    targets: [
        .target(name: "MangoYCore"),
        .testTarget(name: "MangoYCoreTests", dependencies: ["MangoYCore"]),
    ]
)
