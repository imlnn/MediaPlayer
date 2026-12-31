// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "SonoraKit",
    platforms: [.macOS("26.0"), .iOS("26.0")],
    products: [.library(name: "SonoraKit", targets: ["SonoraKit"])],
    targets: [.target(name: "SonoraKit", resources: [.process("Resources")]), .testTarget(name: "SonoraKitTests", dependencies: ["SonoraKit"])]
)
