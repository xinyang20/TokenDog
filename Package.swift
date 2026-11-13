// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TokenDogCore",
    defaultLocalization: "zh-Hans",
    platforms: [.macOS(.v14)],
    products: [.library(name: "TokenDogCore", targets: ["TokenDogCore"])],
    targets: [
        .target(name: "CZstd", exclude: ["LICENSE"], publicHeadersPath: "include"),
        .target(name: "TokenDogCore", dependencies: ["CZstd"], resources: [.process("Resources")]),
        .testTarget(name: "TokenDogCoreTests", dependencies: ["TokenDogCore"])
    ]
)
