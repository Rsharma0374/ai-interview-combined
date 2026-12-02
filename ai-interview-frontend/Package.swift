// swift-tools-version:5.10
import PackageDescription

// The app is a plain SwiftPM package so it builds with `swift build` (Command Line Tools)
// and opens directly in Xcode (File > Open > Package.swift).
//
// The linker flag embeds Config/Info.plist into the executable so that macOS privacy
// prompts (microphone, speech recognition) work even when launched with `swift run`.
// scripts/build-app.sh additionally wraps the binary in a signed .app bundle.
let package = Package(
    name: "AIInterviewAssistant",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "AIInterviewAssistant", targets: ["AIInterviewAssistant"]),
        .library(name: "InterviewCore", targets: ["InterviewCore"]),
    ],
    targets: [
        .target(
            name: "InterviewCore",
            path: "Sources/InterviewCore"
        ),
        .executableTarget(
            name: "AIInterviewAssistant",
            dependencies: ["InterviewCore"],
            path: "Sources/AIInterviewAssistant",
            linkerSettings: [
                .unsafeFlags([
                    "-Xlinker", "-sectcreate",
                    "-Xlinker", "__TEXT",
                    "-Xlinker", "__info_plist",
                    "-Xlinker", "Config/Info.plist",
                ]),
            ]
        ),
        .testTarget(
            name: "InterviewCoreTests",
            dependencies: ["InterviewCore"],
            path: "Tests/InterviewCoreTests"
        ),
    ]
)
