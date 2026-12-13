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
        .target(name: "CProjectLock"),
        .target(name: "CModelDigest", linkerSettings: [
            .linkedLibrary("bcrypt", .when(platforms: [.windows])),
            .linkedLibrary("crypto", .when(platforms: [.linux]))
        ]),
        .target(
            name: "CColorCodec",
            linkerSettings: [
                .linkedLibrary("compression", .when(platforms: [.macOS])),
                .linkedLibrary("dl", .when(platforms: [.linux]))
            ]
        ),
        .target(
            name: "DesktopBridge",
            dependencies: [
                "CColorCodec", "CProjectLock", "CModelDigest",
                .product(name: "BlitzRecorderDomain", package: "BlitzRecorderDomain"),
                .product(name: "BlitzRecorderEngine", package: "BlitzRecorderEngine")
            ]
        ),
        .testTarget(name: "DesktopBridgeTests", dependencies: ["DesktopBridge"])
    ]
)
