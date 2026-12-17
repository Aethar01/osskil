// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Osskil",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .library(name: "OsskilCore", targets: ["OsskilCore"]),
        .executable(name: "Osskil", targets: ["Osskil"]),
    ],
    targets: [
        .systemLibrary(
            name: "CWhisper",
            path: "Sources/CWhisper"
        ),
        .target(
            name: "OsskilCore",
            dependencies: ["CWhisper"],
            path: "Sources/OsskilCore",
            cSettings: [
                .unsafeFlags(["-I/opt/homebrew/include"]),
            ],
            swiftSettings: [
                .unsafeFlags(["-I/opt/homebrew/include"]),
            ],
            linkerSettings: [
                .unsafeFlags([
                    "-L/opt/homebrew/lib",
                    "-lwhisper",
                    "-lparakeet",
                    "-lggml",
                    "-lggml-base",
                    "-Xlinker", "-rpath", "-Xlinker", "/opt/homebrew/lib",
                    "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks",
                ]),
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("IOKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("AppKit"),
                .linkedFramework("ServiceManagement"),
            ]
        ),
        .executableTarget(
            name: "Osskil",
            dependencies: ["OsskilCore"],
            path: "Sources/Osskil",
            swiftSettings: [
                .unsafeFlags(["-I/opt/homebrew/include"]),
            ]
        ),
        .testTarget(
            name: "OsskilCoreTests",
            dependencies: ["OsskilCore"],
            path: "Tests/OsskilCoreTests",
            swiftSettings: [
                .unsafeFlags(["-I/opt/homebrew/include"]),
            ]
        ),
    ]
)
