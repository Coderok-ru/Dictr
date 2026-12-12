// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Dictr",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Dictr", targets: ["Dictr"]),
        .library(name: "DictrCore", targets: ["DictrCore"]),
    ],
    dependencies: [
        .package(url: "https://github.com/FluidInference/FluidAudio.git", branch: "main")
    ],
    targets: [
        .target(
            name: "DictrCore",
            path: "Sources/DictrCore"
        ),
        .executableTarget(
            name: "Dictr",
            dependencies: [
                "DictrCore",
                .product(name: "FluidAudio", package: "FluidAudio"),
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("Speech"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("Carbon"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("Security"),
            ]
        ),
        .testTarget(
            name: "DictrTests",
            dependencies: ["DictrCore"],
            path: "Tests/DictrTests"
        ),
    ]
)
