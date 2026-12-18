// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "EmpirBusKit",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "EmpirBusKit", targets: ["EmpirBusKit"]),
        .executable(name: "rvctl", targets: ["rvctl"]),
    ],
    targets: [
        .target(name: "EmpirBusKit", path: "Sources/EmpirBusKit"),
        .executableTarget(name: "rvctl", dependencies: ["EmpirBusKit"], path: "Sources/rvctl"),
        .testTarget(
            name: "EmpirBusKitTests",
            dependencies: ["EmpirBusKit"],
            path: "Tests/EmpirBusKitTests",
            resources: [.copy("Fixtures")]
        ),
    ]
)
