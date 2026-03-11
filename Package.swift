// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "hutong-zip",
    platforms: [
        .macOS(.v12)
    ],
    products: [
        .library(name: "HutongZipCore", targets: ["HutongZipCore"]),
        .executable(name: "hutong-zip", targets: ["hutong-zip"]),
        .executable(name: "hutong-zip-app", targets: ["hutong-zip-app"]),
        .executable(name: "hutong-zip-finder-action", targets: ["hutong-zip-finder-action"])
    ],
    targets: [
        .target(
            name: "HutongZipCore",
            linkerSettings: [
                .linkedLibrary("sqlite3")
            ]
        ),
        .executableTarget(
            name: "hutong-zip",
            dependencies: ["HutongZipCore"]
        ),
        .executableTarget(
            name: "hutong-zip-app",
            dependencies: ["HutongZipCore"]
        ),
        .executableTarget(
            name: "hutong-zip-finder-action",
            dependencies: ["HutongZipCore"]
        ),
        .testTarget(
            name: "HutongZipCoreTests",
            dependencies: ["HutongZipCore"]
        )
    ]
)
