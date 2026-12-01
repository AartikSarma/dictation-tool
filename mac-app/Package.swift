// swift-tools-version:5.9
// Dictation: a native macOS menu bar app for private hold-to-talk dictation.
//
// DictationCore holds the logic that needs only Foundation (settings,
// vocabulary, text rules, the HTTP clients and the pipeline), so it can be
// tested without a microphone or a window. Dictation is the app itself.
import PackageDescription

let package = Package(
    name: "Dictation",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Dictation", targets: ["Dictation"]),
    ],
    targets: [
        .target(name: "DictationCore"),
        .executableTarget(name: "Dictation", dependencies: ["DictationCore"]),
        .testTarget(name: "DictationCoreTests", dependencies: ["DictationCore"]),
    ]
)
