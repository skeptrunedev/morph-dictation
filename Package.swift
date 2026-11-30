// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "MorphDictation",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "MorphDictation", targets: ["MorphDictation"]),
        .executable(name: "MorphDictationRelaunch", targets: ["MorphDictationRelaunch"]),
        .executable(name: "dictation-smoke", targets: ["DictationSmoke"])
    ],
    targets: [
        .target(name: "DictationCore"),
        .target(name: "DictationMac", dependencies: ["DictationCore"]),
        .executableTarget(name: "MorphDictation", dependencies: ["DictationCore", "DictationMac"]),
        .executableTarget(name: "MorphDictationRelaunch", dependencies: ["DictationCore", "DictationMac"]),
        .executableTarget(name: "DictationSmoke", dependencies: ["DictationCore", "DictationMac"])
    ],
    swiftLanguageModes: [.v5]
)
