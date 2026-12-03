// swift-tools-version: 6.0
// WHY: Defines the native macOS 14+ SwiftPM package for Ziran.
// WHAT: Single executable target `Ziran` plus `ZiranTests`, backed by Apple `swift-markdown` (cmark-gfm) and `HighlightSwift`.
// WHERE: Root manifest for `apps/macos/`, built by `Makefile` and `swift build` / `swift test`.
// INVARIANTS: macOS 14 minimum; native SwiftUI/AppKit rendering (zero WebView).

import PackageDescription

let package = Package(
    name: "Ziran",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "Ziran", targets: ["Ziran"])
    ],
    dependencies: [
        .package(url: "https://github.com/swiftlang/swift-markdown.git", from: "0.5.0"),
        .package(url: "https://github.com/appstefan/HighlightSwift.git", from: "1.2.0"),
    ],
    targets: [
        .executableTarget(
            name: "Ziran",
            dependencies: [
                .product(name: "Markdown", package: "swift-markdown"),
                .product(name: "HighlightSwift", package: "HighlightSwift"),
            ],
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
