// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DroidMirror",
    defaultLocalization: "es",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(
            name: "DroidMirror",
            targets: ["DroidMirror"]
        )
    ],
    targets: [
        .executableTarget(
            name: "DroidMirror",
            path: "Sources/DroidMirror",
            resources: [
                .copy("../../Resources/scrcpy-server"),
                .copy("../../Resources/scrcpy-version.txt")
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreImage"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("Network"),
                .linkedFramework("VideoToolbox")
            ]
        ),
        .testTarget(
            name: "DroidMirrorTests",
            dependencies: ["DroidMirror"],
            path: "Tests/DroidMirrorTests"
        )
    ]
)
