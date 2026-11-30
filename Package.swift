// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "FamilyTVAssistant",
    platforms: [
        .iOS(.v15),
        .macOS(.v13),
    ],
    products: [
        .library(name: "FamilyTVCore", targets: ["FamilyTVCore"]),
        .executable(name: "family-tv", targets: ["FamilyTVCLI"]),
    ],
    targets: [
        .target(name: "FamilyTVCore"),
        .executableTarget(name: "FamilyTVCLI", dependencies: ["FamilyTVCore"]),
        .testTarget(name: "FamilyTVCoreTests", dependencies: ["FamilyTVCore"]),
    ]
)
