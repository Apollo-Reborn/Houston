// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Houston",
    platforms: [
        // iOS 14 is Apollo-Reborn's device floor; tests run on macOS.
        .iOS(.v14),
        .macOS(.v11),
    ],
    products: [
        .library(name: "Houston", targets: ["Houston"]),
    ],
    targets: [
        .target(name: "Houston", exclude: ["README.md"]),
        .testTarget(name: "HoustonTests", dependencies: ["Houston"]),
    ]
)
