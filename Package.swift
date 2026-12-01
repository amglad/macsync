// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "MacSync",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "MacSync", targets: ["MacSync"])
    ],
    targets: [
        // Pure logic: models, rsync command building, output parsing, process running.
        .target(name: "MacSyncCore"),
        // SwiftUI menu bar app.
        .executableTarget(name: "MacSync", dependencies: ["MacSyncCore"]),
        .testTarget(name: "MacSyncCoreTests", dependencies: ["MacSyncCore"]),
    ]
)
