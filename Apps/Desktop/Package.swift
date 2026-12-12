// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Desktop",
    platforms: [.macOS(.v13)],
    products: [.library(name: "DesktopBridge", targets: ["DesktopBridge"])],
    dependencies: [
        .package(path: "../../Packages/BlitzRecorderDomain"),
        .package(path: "../../Packages/BlitzRecorderEngine")
    ],
    targets: [
        .target(
            name: "DesktopBridge",
            dependencies: [
                .product(name: "BlitzRecorderDomain", package: "BlitzRecorderDomain"),
                .product(name: "BlitzRecorderEngine", package: "BlitzRecorderEngine")
            ]
        ),
        .testTarget(name: "DesktopBridgeTests", dependencies: ["DesktopBridge"])
    ]
)
