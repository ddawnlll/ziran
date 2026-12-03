// swift-tools-version: 6.0
// WHY: Defines the native macOS 14+ SwiftPM package for Ziran with zero third-party dependencies.
// WHAT: Single executable target `Ziran` plus `ZiranTests` unit/integration test target.
// WHERE: Root manifest for `apps/macos/`, built by `Makefile` and `swift build` / `swift test`.
// INVARIANTS: macOS 14 minimum; no external package dependencies; system frameworks and system zlib only.

import PackageDescription

let package = Package(
    name: "Ziran",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "Ziran", targets: ["Ziran"])
    ],
    targets: [
        .executableTarget(
            name: "Ziran",
            path: "Sources/Ziran",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ],
            linkerSettings: [
                .linkedLibrary("z")
            ]
        ),
        .testTarget(
            name: "ZiranTests",
            dependencies: ["Ziran"],
            path: "Tests/ZiranTests",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        )
    ]
)
