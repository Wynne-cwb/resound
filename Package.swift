// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Resound",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "resound", targets: ["resound"]),
        .executable(name: "ResoundApp", targets: ["ResoundApp"]),
        .library(name: "ResoundCore", targets: ["ResoundCore"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.5.0"),
        // 锁 <0.15.5：0.15.5 删掉了 Sources/FluidAudio/DownloadUtils.swift，而 Diarizer.swift 用
        // `DownloadUtils.loadModels`（patch 版本里的 breaking change）。`from:` 会一路解析上去 →
        // 干净机器 clone 后必编译失败。上界卡在 0.15.5 而非 exact，patch 修复仍能进来。
        .package(url: "https://github.com/FluidInference/FluidAudio.git", "0.15.0"..<"0.15.5"),
        .package(url: "https://github.com/apple/swift-markdown.git", from: "0.4.0"),
        // >=0.10.2: Swift 6.4 (Xcode 27) rejects 0.10.1's NetworkTransport with data-race errors.
        // The old <0.10.2 cap only existed for the Swift 6.0 toolchain, which is gone.
        .package(url: "https://github.com/modelcontextprotocol/swift-sdk.git", "0.10.2"..<"1.0.0"),
        // 自定义 stdio 子进程 Transport 需符合 swift-sdk 的 Transport 协议（logger: Logging.Logger）。
        // swift-sdk 已传递依赖 swift-log；这里显式声明以便 ResoundCore `import Logging`。
        .package(url: "https://github.com/apple/swift-log.git", from: "1.5.0"),
    ],
    targets: [
        .target(
            name: "CSQLiteVec",
            cSettings: [.define("SQLITE_CORE")],
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        // sherpa-onnx 声纹 C API：链接 Vendor 下的纯静态库（由 scripts/build-sherpa-onnx.sh 生成）。
        .target(
            name: "CSherpaOnnx",
            cSettings: [.unsafeFlags(["-I", "Vendor/sherpa-onnx/include"])],
            linkerSettings: [
                .unsafeFlags(["-L", "Vendor/sherpa-onnx/lib", "-lsherpa-onnx", "-lonnxruntime"]),
                .linkedLibrary("c++"),
                .linkedFramework("Foundation"),
            ]
        ),
        // Catches Objective-C exceptions (Swift cannot), e.g. from ScriptingBridge in MeetWatcher.
        .target(name: "CObjCSafe"),
        .target(
            name: "ResoundCore",
            dependencies: [
                "CSQLiteVec",
                "CSherpaOnnx",
                "CObjCSafe",
                .product(name: "FluidAudio", package: "FluidAudio"),
                .product(name: "MCP", package: "swift-sdk"),
                .product(name: "Logging", package: "swift-log"),
            ],
            resources: [.copy("Resources/TSCharacters.txt"), .copy("Resources/moss_modal.py"),
                        .copy("Resources/live_asr.py"), .copy("Resources/live_mt.py")],   // live transcript sidecars
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "resound",
            dependencies: [
                "ResoundCore",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "ResoundApp",
            dependencies: [
                "ResoundCore",
                .product(name: "Markdown", package: "swift-markdown"),
            ],
            resources: [.copy("Resources/MCPIcons")],   // MCP 来源品牌图标（SVG，NSImage 原生渲染）
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "ResoundCoreTests",
            dependencies: ["ResoundCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
