// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "BlitzRecorderEngine",
    platforms: [.macOS(.v13), .iOS(.v16)],
    products: [
        .library(name: "BlitzRecorderEngine", targets: ["BlitzRecorderEngine"])
    ],
    dependencies: [
        .package(path: "../BlitzRecorderDomain")
    ],
    targets: [
        .target(
            name: "BlitzRecorderEngine",
            dependencies: [
                .product(name: "BlitzRecorderDomain", package: "BlitzRecorderDomain")
            ],
            swiftSettings: [.enableExperimentalFeature("StrictConcurrency")]
        ),
        .testTarget(
            name: "BlitzRecorderEngineTests",
            dependencies: [
                "BlitzRecorderEngine",
                .product(name: "BlitzRecorderDomain", package: "BlitzRecorderDomain")
            ]
        )
    ]
)
