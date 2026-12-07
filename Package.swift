// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "lumi-apple",
    // UI copy: String Catalogs in LumiKit/Resources (pt-BR + en; L10n).
    defaultLocalization: "en",
    platforms: [
        .iOS(.v18),
        // Phase 3 (Q4): the Mac requires macOS 26 (Foundation Models,
        // Spotlight-run App Intents, Liquid Glass). iOS / visionOS keep
        // compiling at their old floors; they do not ship.
        .macOS(.v26),
        .visionOS(.v2)
    ],
    products: [
        .library(name: "LumiKit", targets: ["LumiKit"]),
        .library(name: "LumiUI", targets: ["LumiUI"])
    ],
    dependencies: [
        .package(url: "https://github.com/swiftlang/swift-markdown.git", from: "0.5.0"),
        // Yjs CRDT binding for the Apple client. Wire-compatible with the
        // server's yrs (Rust) — same lib0-v1 encoding for state vectors
        // and updates. Frozen-since-2024 (0.2.1) wrapper around yrs via
        // UniFFI; we contain it behind the LumiCRDT actor so the Swift 6
        // strict-concurrency surface stays small. Phase H slice 1.
        .package(url: "https://github.com/y-crdt/yswift.git", from: "0.2.1")
    ],
    targets: [
        .target(
            name: "LumiKit",
            dependencies: [
                .product(name: "Markdown", package: "swift-markdown"),
                // yswift's prebuilt yniffiFFI.xcframework ships only
                // ios / ios-simulator / macos slices — no visionOS. Link
                // it only where a slice exists; LumiCRDT compiles to an
                // unavailable stub elsewhere (see LumiCRDT.isSupported)
                // and callers fall back to the text-diff save path.
                .product(
                    name: "YSwift",
                    package: "yswift",
                    condition: .when(platforms: [.macOS, .iOS, .macCatalyst])
                )
            ],
            path: "Sources/LumiKit",
            // String Catalogs (`<table>.xcstrings`), one per UI area;
            // looked up by `L10n` through Bundle.module.
            resources: [.process("Resources")]
        ),
        .target(
            name: "LumiUI",
            dependencies: ["LumiKit"],
            path: "Sources/LumiUI"
        ),
        .testTarget(
            name: "LumiKitTests",
            dependencies: ["LumiKit"],
            path: "Tests/LumiKitTests",
            // Cross-check fixtures are read from disk by path.
            exclude: ["Fixtures"]
        ),
        .testTarget(
            name: "LumiUITests",
            dependencies: ["LumiUI"],
            path: "Tests/LumiUITests",
            // Snapshot baselines are read from disk by path, not bundled.
            exclude: ["__Snapshots__", "Fixtures"]
        ),
        // XCTest performance tests + the shared bench corpus
        // (docs/PERF-BUDGETS.md). Run alone: swift test --filter LumiPerfTests
        .testTarget(
            name: "LumiPerfTests",
            dependencies: ["LumiKit", "LumiUI"],
            path: "Tests/LumiPerfTests"
        )
    ],
    swiftLanguageModes: [.v6]
)
