// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MarkeryKit",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "MarkeryKit", targets: ["MarkeryModel", "MarkeryEngine"])
    ],
    dependencies: [
        // ours too: splits songs into stems
        .package(
            url: "https://github.com/garethnunns/markery-stems", revision: "56ceb447ff5d672c3c05d61664b22bf7edf20ebb"),
        // MIT: finds and installs newer versions of the app
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.11.2"),
    ],
    targets: [
        .target(name: "MarkeryModel"),
        .target(
            name: "MarkeryEngineCore",
            // fast in debug builds too, or a debug app can't keep up with the audio
            cxxSettings: [.unsafeFlags(["-O2"])],
            linkerSettings: [.linkedFramework("CoreAudio")]),
        .target(name: "MarkeryEngine", dependencies: ["MarkeryEngineCore", "MarkeryModel"]),
        .target(name: "MarkeryFormats", dependencies: ["MarkeryModel"]),
        .target(name: "MarkeryRemote"),
        .target(
            name: "MarkeryAnalysis", dependencies: ["MarkeryModel"],
            // as above: unoptimised, a song takes minutes
            swiftSettings: [.unsafeFlags(["-O"])]),
        .executableTarget(
            name: "Markery",
            dependencies: [
                "MarkeryAnalysis", "MarkeryEngine", "MarkeryFormats", "MarkeryModel", "MarkeryRemote",
                .product(name: "MarkeryStems", package: "markery-stems"), .product(name: "Sparkle", package: "Sparkle"),
            ],
            // where the app keeps Sparkle
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]),
        .executableTarget(name: "playback-soak", dependencies: ["MarkeryEngine"]),
        .executableTarget(name: "timeline-spike"),
        .executableTarget(name: "demo-project", dependencies: ["MarkeryEngine", "MarkeryEngineCore", "MarkeryModel"]),
        .testTarget(
            name: "MarkeryTests",
            dependencies: ["Markery", "MarkeryRemote", .product(name: "MarkeryStems", package: "markery-stems")]),
        .testTarget(
            name: "MarkeryAnalysisTests", dependencies: ["MarkeryAnalysis", "MarkeryModel"],
            // they make a lot of music
            swiftSettings: [.unsafeFlags(["-O"])]),
        .testTarget(name: "MarkeryModelTests", dependencies: ["MarkeryModel"]),
        .testTarget(name: "MarkeryFormatsTests", dependencies: ["MarkeryFormats", "MarkeryModel"]),
        .testTarget(name: "MarkeryEngineTests", dependencies: ["MarkeryEngine", "MarkeryEngineCore", "MarkeryModel"]),
    ],
    cxxLanguageStandard: .cxx20
)
