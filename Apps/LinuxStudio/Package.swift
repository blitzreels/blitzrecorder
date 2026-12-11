// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "LinuxStudio",
    platforms: [.macOS(.v13)],
    dependencies: [
        .package(path: "../../Packages/BlitzRecorderEngine"),
        .package(path: "../../Packages/BlitzRecorderDomain")
    ],
    targets: [
        .executableTarget(
            name: "StudioBridgeCLI",
            dependencies: [
                .product(name: "BlitzRecorderEngine", package: "BlitzRecorderEngine"),
                .product(name: "BlitzRecorderDomain", package: "BlitzRecorderDomain")
            ]
        )
    ]
)
