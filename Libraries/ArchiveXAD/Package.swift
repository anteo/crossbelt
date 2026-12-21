// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ArchiveXAD",
    platforms: [.macOS(.v14)],
    products: [.library(name: "ArchiveXADBridge", targets: ["ArchiveXADBridge"])],
    targets: [
        .binaryTarget(name: "XADMaster", path: "XADMaster.xcframework"),
        .binaryTarget(name: "UniversalDetector", path: "UniversalDetector.xcframework"),
        .target(name: "ArchiveXADBridge", dependencies: ["XADMaster", "UniversalDetector"],
                cSettings: [.unsafeFlags(["-fobjc-arc"])]),
    ]
)
