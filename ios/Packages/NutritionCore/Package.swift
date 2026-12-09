// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "NutritionCore",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "NutritionCore", targets: ["NutritionCore"]),
    ],
    targets: [
        .target(name: "NutritionCore", resources: [.process("Resources")]),
        .testTarget(name: "NutritionCoreTests", dependencies: ["NutritionCore"]),
    ],
    swiftLanguageModes: [.v5]
)
