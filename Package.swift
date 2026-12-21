// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "gradelink",
    platforms: [.macOS(.v15)],
    targets: [
        .target(name: "CVirtualDisplay"),
        .target(name: "GradeLinkCore"),
        .executableTarget(name: "gradelink", dependencies: ["CVirtualDisplay", "GradeLinkCore"]),
        .testTarget(name: "GradeLinkTests", dependencies: ["GradeLinkCore"]),
    ],
    swiftLanguageModes: [.v5]
)
