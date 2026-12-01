// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Sectr",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(
            name: "SectrCore",
            targets: ["SectrCore"]
        ),
        .executable(
            name: "sectr-bench",
            targets: ["SectrCLI"]
        )
    ],
    targets: [
        .target(
            name: "SectrCore",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ],
            linkerSettings: [
                .linkedLibrary("sqlite3"),
                .linkedFramework("CoreServices")
            ]
        ),
        .executableTarget(
            name: "SectrCLI",
            dependencies: ["SectrCore"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .testTarget(
            name: "SectrCoreTests",
            dependencies: ["SectrCore"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        )
    ]
)
