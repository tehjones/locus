// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Locus",
    platforms: [.macOS(.v13)],
    targets: [
        .target(
            name: "LocusCore",
            path: "Sources/LocusCore"
        ),
        .executableTarget(
            name: "Locus",
            dependencies: ["LocusCore"],
            path: "Sources/Locus"
        ),
        .executableTarget(
            name: "LocusCoreTests",
            dependencies: ["LocusCore"],
            path: "Tests/LocusCoreTests"
        ),
    ]
)
