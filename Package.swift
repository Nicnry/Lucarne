// swift-tools-version:6.0
import PackageDescription

// Le moteur Rust doit être compilé d'abord : ./build.sh ou ./test.sh s'en chargent.
let package = Package(
    name: "Lucarne",
    platforms: [.macOS(.v15)],
    targets: [
        .target(name: "CLucarne", linkerSettings: [
            .unsafeFlags(["-L\(Context.packageDirectory)/core/target/release"]), .linkedLibrary("lucarne_core"),
        ]),
        .target(name: "LucarneCore", dependencies: ["CLucarne"]),
        .executableTarget(name: "Lucarne", dependencies: ["LucarneCore"]),
        .testTarget(name: "LucarneCoreTests", dependencies: ["LucarneCore"]),
    ],
    swiftLanguageModes: [.v5]
)
