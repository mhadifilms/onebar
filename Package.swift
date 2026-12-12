// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "onebar",
    platforms: [.macOS(.v26)],
    products: [.executable(name: "onebar", targets: ["onebar"])],
    targets: [
        .executableTarget(name: "onebar", path: "Sources", swiftSettings: [.unsafeFlags(["-Xcc", "-DACCELERATE_NEW_LAPACK"])],
            linkerSettings: [.linkedFramework("Carbon"), .linkedFramework("Accelerate"), .linkedLibrary("z")]),
        .testTarget(name: "OneBarCoreTests", dependencies: ["onebar"])
    ],
    swiftLanguageModes: [.v5]
)
