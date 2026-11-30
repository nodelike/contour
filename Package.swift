// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "eqrs",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .executable(name: "eqrs", targets: ["EQApp"]),
        .executable(name: "eqrs-cli", targets: ["eqrs-cli"]),
        .library(name: "EQAppCore", targets: ["EQAppCore"]),
    ],
    targets: [
        .target(
            name: "EQCoreC",
            path: "Sources/EQCoreC",
            publicHeadersPath: "include",
            cxxSettings: [
                .unsafeFlags(["-Werror=function-effects", "-O3"])
            ],
            linkerSettings: [
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("Accelerate"),
                .linkedFramework("Foundation"),
                .linkedFramework("CoreFoundation"),
                .linkedFramework("IOKit"),
            ]
        ),
        .target(
            name: "EQAppCore",
            dependencies: ["EQCoreC"],
            path: "Sources/EQAppCore",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
        .executableTarget(
            name: "EQApp",
            dependencies: ["EQCoreC", "EQAppCore"],
            path: "Sources/EQApp",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("CoreAudio"),
            ]
        ),
        .executableTarget(
            name: "eqrs-cli",
            dependencies: ["EQCoreC"],
            path: "Sources/eqrs-cli",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
        .testTarget(
            name: "EQCoreTests",
            dependencies: ["EQCoreC", "EQAppCore"],
            path: "Tests/EQCoreTests",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
    ],
    cxxLanguageStandard: .cxx20
)
