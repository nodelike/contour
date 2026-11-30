// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Contour",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .executable(name: "Contour", targets: ["EQApp"]),
        .executable(name: "contour-cli", targets: ["ContourCLI"]),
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
                .linkedFramework("AppKit"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("CoreFoundation"),
                .linkedFramework("Foundation"),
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
            dependencies: ["EQAppCore"],
            path: "Sources/EQApp",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
            ]
        ),
        .executableTarget(
            name: "ContourCLI",
            dependencies: ["EQCoreC", "EQAppCore"],
            path: "Sources/ContourCLI",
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
