// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "MacDownloader",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "MacDownloaderCore",
            targets: ["MacDownloaderCore"]
        ),
        .executable(
            name: "MacDownloader",
            targets: ["MacDownloaderApp"]
        )
    ],
    targets: [
        .target(
            name: "MacDownloaderCore",
            linkerSettings: [
                .linkedLibrary("sqlite3")
            ]
        ),
        .executableTarget(
            name: "MacDownloaderApp",
            dependencies: ["MacDownloaderCore"]
        ),
        .testTarget(
            name: "MacDownloaderCoreTests",
            dependencies: ["MacDownloaderCore"]
        )
    ]
)
