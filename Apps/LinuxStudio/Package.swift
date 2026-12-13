// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "LinuxStudio",
    platforms: [.macOS("15.0")],
    dependencies: [
        .package(path: "../Desktop"),
        .package(path: "../../Packages/BlitzRecorderEngine"),
        .package(path: "../../Packages/BlitzRecorderDomain")
    ],
    targets: [
        .executableTarget(
            name: "StudioBridgeCLI",
            dependencies: [
                .product(name: "BlitzRecorderEngine", package: "BlitzRecorderEngine"),
                .product(name: "DesktopBridge", package: "Desktop"),
                .product(name: "BlitzRecorderDomain", package: "BlitzRecorderDomain")
            ]
        )
    ]
)
