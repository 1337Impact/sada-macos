// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Sada",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "SadaCore",
            targets: ["SadaCore"]
        ),
        .executable(
            name: "Sada",
            targets: ["SadaApp"]
        ),
        .executable(
            name: "SadaSmokeTest",
            targets: ["SadaSmokeTest"]
        ),
    ],
    targets: [
        .target(
            name: "SadaCore",
            path: "Sources/SadaCore",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
        .executableTarget(
            name: "SadaApp",
            dependencies: ["SadaCore"],
            path: "Sources/SadaApp",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
        .executableTarget(
            name: "SadaSmokeTest",
            dependencies: ["SadaCore"],
            path: "Sources/SadaSmokeTest",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
        .testTarget(
            name: "SadaCoreTests",
            dependencies: ["SadaCore"],
            path: "Tests/SadaCoreTests",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
    ]
)
