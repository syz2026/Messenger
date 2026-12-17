// swift-tools-version: 6.0
import PackageDescription
import Foundation

// MLX (real on-device Gemma inference) requires the Metal toolchain, which ships
// only with full Xcode. To keep the app buildable/runnable with the Command Line
// Tools alone, the MLX dependency + ReplyLocalInference target are opt-in via an
// environment flag. Enable real inference with:  REPLYLOCAL_ENABLE_MLX=1 swift build
let enableMLX = ProcessInfo.processInfo.environment["REPLYLOCAL_ENABLE_MLX"] == "1"

// NOTE: The global hotkey is implemented directly with Carbon's RegisterEventHotKey
// (see Sources/ReplyLocalApp/Hotkey) instead of a SwiftUI-based package, because
// packages that use the #Preview macro cannot compile with the Command Line Tools
// (the PreviewsMacros plugin ships only with full Xcode).
var packageDependencies: [Package.Dependency] = [
    .package(url: "https://github.com/groue/GRDB.swift", from: "7.0.0"),
]

var appDependencies: [Target.Dependency] = [
    "ReplyLocalCore"
]

var appSwiftSettings: [SwiftSetting] = []
var extraTargets: [Target] = []
var extraProducts: [Product] = []

let enableQwen = ProcessInfo.processInfo.environment["REPLYLOCAL_QWEN"] == "1"
var appLinkerSettings: [LinkerSetting] = []
if enableQwen {
    appDependencies.append("ReplyLocalQwen")
    appSwiftSettings.append(.define("QWEN_ENABLED"))
    appLinkerSettings.append(.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"]))
    extraTargets += [
        .binaryTarget(name: "llama", path: ".runtime/llama.xcframework"),
        .target(name: "ReplyLocalQwen", dependencies: ["ReplyLocalCore", "llama"])
    ]
} else if enableMLX {
    packageDependencies += [
        .package(url: "https://github.com/ml-explore/mlx-swift-lm", .upToNextMajor(from: "3.31.3")),
        .package(url: "https://github.com/ml-explore/mlx-swift", from: "0.31.0"),
        .package(url: "https://github.com/huggingface/swift-huggingface", from: "0.9.0"),
        .package(url: "https://github.com/huggingface/swift-transformers", from: "1.3.0"),
    ]
    appDependencies.append("ReplyLocalInference")
    appSwiftSettings.append(.define("MLX_ENABLED"))
    extraTargets.append(
        .target(
            name: "ReplyLocalInference",
            dependencies: [
                "ReplyLocalCore",
                .product(name: "MLX", package: "mlx-swift"),
                .product(name: "MLXLLM", package: "mlx-swift-lm"),
                .product(name: "MLXLMCommon", package: "mlx-swift-lm"),
                .product(name: "MLXHuggingFace", package: "mlx-swift-lm"),
                .product(name: "HuggingFace", package: "swift-huggingface"),
                .product(name: "Tokenizers", package: "swift-transformers"),
            ],
            path: "Sources/ReplyLocalInference"
        )
    )
    // Tiny CLI to verify/warm real Gemma inference outside the GUI.
    extraTargets.append(
        .executableTarget(
            name: "MLXSmoke",
            dependencies: ["ReplyLocalCore", "ReplyLocalInference"],
            path: "Sources/MLXSmoke"
        )
    )
    extraProducts.append(.executable(name: "MLXSmoke", targets: ["MLXSmoke"]))
}

let package = Package(
    name: "ReplyLocal",
    platforms: [
        .macOS(.v14),
        .iOS("26.0"),   // iOS app uses Apple Foundation Models (system on-device model)
    ],
    products: [
        .executable(name: "ReplyLocalApp", targets: ["ReplyLocalApp"]),
        .library(name: "ReplyLocalCore", targets: ["ReplyLocalCore"]),
        .library(name: "ReplyLocalFM", targets: ["ReplyLocalFM"]),
    ] + extraProducts,
    dependencies: packageDependencies,
    targets: [
        .target(
            name: "ReplyLocalCore",
            dependencies: [
                .product(name: "GRDB", package: "GRDB.swift")
            ],
            path: "Sources/ReplyLocalCore"
        ),
        .executableTarget(
            name: "ReplyLocalApp",
            dependencies: appDependencies,
            path: "Sources/ReplyLocalApp",
            swiftSettings: appSwiftSettings,
            linkerSettings: appLinkerSettings
        ),
        // Apple Foundation Models generator (iOS 26 / macOS 26). Compiles to an
        // empty module where the FoundationModels framework is unavailable
        // (everything inside is #if canImport(FoundationModels)).
        .target(
            name: "ReplyLocalFM",
            dependencies: ["ReplyLocalCore"],
            path: "Sources/ReplyLocalFM"
        ),
        .target(
            name: "ReplyLocalSharedHandoff",
            path: "ios/Shared",
            sources: ["SharedTextHandoff.swift", "ShareInbox.swift"]
        ),
        // XCTest / swift-testing are not bundled with the Command Line Tools, so the
        // test suite is a plain executable with a tiny assertion harness. Run it with:
        //   swift run ReplyLocalTests
        .executableTarget(
            name: "ReplyLocalTests",
            dependencies: [
                "ReplyLocalCore",
                "ReplyLocalFM",
                "ReplyLocalSharedHandoff",
                .product(name: "GRDB", package: "GRDB.swift"),
            ],
            path: "Tests/ReplyLocalTests",
            resources: [.copy("Fixtures")]
        ),
    ] + extraTargets
)
