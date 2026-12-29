// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Gecko",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(name: "GeckoCore", targets: ["GeckoCore"]),
        .executable(name: "Gecko", targets: ["Gecko"])
    ],
    targets: [
        .target(
            name: "GeckoCore",
            path: "Sources/GeckoCore",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("Vision"),
                .linkedFramework("CoreImage"),
                .linkedFramework("Carbon"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("UserNotifications"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("AVKit"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("Translation"),
                .linkedFramework("NaturalLanguage")
            ]
        ),
        .executableTarget(
            name: "Gecko",
            dependencies: ["GeckoCore"],
            path: "Sources/GeckoApp"
        ),
        .testTarget(
            name: "GeckoTests",
            dependencies: ["GeckoCore"],
            path: "Tests/GeckoTests"
        )
    ],
    swiftLanguageModes: [.v5]
)
