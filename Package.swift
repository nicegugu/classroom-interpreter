// swift-tools-version: 6.0
import Foundation
import PackageDescription

// Embed Info.plist into the CLI binary so macOS privacy prompts (speech, mic) have usage strings.
// (The app gets a real Info.plist inside its bundle — see scripts/build_app.sh.)
let infoPlist = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Info.plist").path
let v5: [SwiftSetting] = [.swiftLanguageMode(.v5)]

let package = Package(
    name: "LectureTranslator",
    platforms: [.macOS("27.0")],
    products: [
        .executable(name: "LectureProbe", targets: ["LectureProbe"]),
        .executable(name: "LectureFloat", targets: ["LectureFloat"]),
    ],
    targets: [
        // Recognition → correction → segmentation → translation pipeline, shared by the CLI and the app.
        .target(name: "LectureCore", swiftSettings: v5),
        .executableTarget(
            name: "LectureProbe",
            dependencies: ["LectureCore"],
            swiftSettings: v5,
            linkerSettings: [
                .unsafeFlags(["-Xlinker", "-sectcreate", "-Xlinker", "__TEXT", "-Xlinker", "__info_plist", "-Xlinker", infoPlist])
            ]
        ),
        // Menu bar app with the floating subtitle window.
        .executableTarget(name: "LectureFloat", dependencies: ["LectureCore"], swiftSettings: v5),
    ]
)
