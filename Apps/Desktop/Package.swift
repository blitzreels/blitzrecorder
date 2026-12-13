// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Desktop",
    platforms: [.macOS("15.0")],
    products: [.library(name: "DesktopBridge", targets: ["DesktopBridge"])],
    dependencies: [
        .package(path: "../../Packages/BlitzRecorderCore"),
        .package(path: "../../Packages/BlitzRecorderDomain"),
        .package(path: "../../Packages/BlitzRecorderEngine")
    ],
    targets: [
        .target(name: "CAngleSync"),
        .target(name: "CProjectLock"),
        .target(name: "CCompanion", linkerSettings: [
            .linkedLibrary("ws2_32", .when(platforms: [.windows])),
            .linkedLibrary("iphlpapi", .when(platforms: [.windows])),
            .linkedLibrary("crypt32", .when(platforms: [.windows])),
            .linkedLibrary("advapi32", .when(platforms: [.windows])),
            .linkedLibrary("shell32", .when(platforms: [.windows])),
            .linkedLibrary("bcrypt", .when(platforms: [.windows])),
            .linkedLibrary("crypto", .when(platforms: [.linux]))
        ]),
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
                "CColorCodec", "CProjectLock", "CModelDigest", "CCompanion", "CAngleSync",
                .product(name: "BlitzRecorderCore", package: "BlitzRecorderCore"),
                .product(name: "BlitzRecorderDomain", package: "BlitzRecorderDomain"),
                .product(name: "BlitzRecorderEngine", package: "BlitzRecorderEngine")
            ]
        ),
        .testTarget(name: "DesktopBridgeTests", dependencies: ["DesktopBridge"])
    ]
)
