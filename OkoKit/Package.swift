// swift-tools-version: 6.2
import PackageDescription

// OkoKit is shared by the Oko app and the OkoWidgets extension.
// iOS-only pieces (ActivityKit, AlarmKit, App Intents) are guarded with `#if os(iOS)`,
// so the pure logic can also be tested on the Mac with `swift test`.
let package = Package(
    name: "OkoKit",
    defaultLocalization: "en",
    platforms: [
        .iOS("26.1"),
        .macOS("27.0"),
    ],
    products: [
        .library(name: "OkoKit", targets: ["OkoKit"]),
        .library(name: "OkoNameMatch", targets: ["OkoNameMatch"]),
    ],
    targets: [
        .target(
            name: "OkoKit",
            resources: [
                .copy("Resources/tools.json"),
            ]
        ),
        .target(
            name: "OkoNameMatch",
            resources: [
                .copy("Resources/diminutives_pl.json"),
                .copy("Resources/diminutives_en.json"),
            ]
        ),
        .testTarget(
            name: "OkoKitTests",
            dependencies: ["OkoKit"],
            resources: [.copy("Fixtures")]
        ),
        .testTarget(
            name: "OkoNameMatchTests",
            dependencies: ["OkoNameMatch"]
        ),
    ]
)
