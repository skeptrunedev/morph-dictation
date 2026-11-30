// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "MorphDictation",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "MorphDictation", targets: ["MorphDictation"]),
        .executable(name: "dictation-smoke", targets: ["DictationSmoke"])
    ],
    targets: [
        .target(name: "DictationCore"),
        .target(name: "DictationMac", dependencies: ["DictationCore"]),
        .executableTarget(name: "MorphDictation", dependencies: ["DictationCore", "DictationMac"]),
        .executableTarget(name: "DictationSmoke", dependencies: ["DictationCore", "DictationMac"]),
        .testTarget(name: "DictationCoreTests", dependencies: ["DictationCore"]),
        .testTarget(name: "DictationMacTests", dependencies: ["DictationMac", "DictationCore"]),
        .testTarget(name: "AppBundleTests", dependencies: ["MorphDictation", "DictationMac", "DictationCore"])
    ],
    swiftLanguageModes: [.v5]
)
