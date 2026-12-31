// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "DustpanCore",
    platforms: [.macOS(.v26)],
    products: [
        .library(
            name: "DustpanCore",
            targets: ["DustpanModel", "DustpanSystem", "DustpanScan", "DustpanPreview", "DustpanExecution"]
        )
    ],
    targets: [
        .target(name: "DustpanModel"),
        .target(name: "DustpanSystem", dependencies: ["DustpanModel"]),
        .target(name: "DustpanScan", dependencies: ["DustpanModel", "DustpanSystem"]),
        .target(name: "DustpanPreview", dependencies: ["DustpanModel", "DustpanSystem"]),
        .target(name: "DustpanExecution", dependencies: ["DustpanModel", "DustpanSystem", "DustpanScan"]),
        .testTarget(name: "DustpanModelTests", dependencies: ["DustpanModel"]),
        .testTarget(name: "DustpanExecutionTests", dependencies: ["DustpanExecution"]),
        .testTarget(name: "DustpanSystemTests", dependencies: ["DustpanSystem"]),
        .testTarget(name: "DustpanScanTests", dependencies: ["DustpanScan"]),
        .testTarget(name: "DustpanPreviewTests", dependencies: ["DustpanPreview"]),
        .testTarget(name: "ArchitectureTests"),
    ]
)
