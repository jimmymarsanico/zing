// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Zing",
    platforms: [
        .macOS(.v13)
    ],
    targets: [
        .executableTarget(name: "Zing"),
        .testTarget(name: "ZingTests", dependencies: ["Zing"], exclude: ["Fixtures"])
    ]
)
