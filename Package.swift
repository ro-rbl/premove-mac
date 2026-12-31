// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Premove",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "PremoveKit", targets: ["PremoveKit"]),
        .executable(name: "premove", targets: ["premove"]),
        .executable(name: "premove-app", targets: ["premove-app"]),
    ],
    targets: [
        .target(name: "PremoveKit"),
        .target(name: "PremoveSystem", dependencies: ["PremoveKit"]),
        .target(name: "PremoveCLI", dependencies: ["PremoveKit", "PremoveSystem"]),
        .target(name: "PremoveMenu", dependencies: ["PremoveKit"]),
        .executableTarget(name: "premove", dependencies: ["PremoveKit", "PremoveSystem", "PremoveCLI"]),
        .executableTarget(name: "premove-app",
                          dependencies: ["PremoveKit", "PremoveSystem", "PremoveCLI", "PremoveMenu"]),
        .testTarget(name: "PremoveKitTests", dependencies: ["PremoveKit"]),
        .testTarget(name: "PremoveSystemTests", dependencies: ["PremoveSystem", "PremoveKit"],
                    exclude: ["Fixtures"]),
        .testTarget(name: "PremoveCLITests", dependencies: ["PremoveCLI", "PremoveKit"]),
        .testTarget(name: "PremoveMenuTests", dependencies: ["PremoveMenu"]),
    ]
)
