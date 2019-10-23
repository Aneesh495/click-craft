// swift-tools-version: 5.9
import PackageDescription

var products: [Product] = [
    .library(name: "CraftCore", targets: ["CraftCore"]),
    .executable(name: "click-craft", targets: ["click-craft"]),
]
var targets: [Target] = [
    .target(name: "CraftCore"),
    .executableTarget(name: "click-craft", dependencies: ["CraftCore"]),
    .executableTarget(name: "CraftChecks", dependencies: ["CraftCore"], path: "Tests/CraftCoreTests"),
]

#if os(macOS)
products.append(.executable(name: "ClickCraft", targets: ["CraftDesktop"]))
targets.append(.executableTarget(name: "CraftDesktop", dependencies: ["CraftCore"]))
#elseif os(Windows)
products.append(.executable(name: "click-craft-win", targets: ["CraftWindows"]))
targets.append(.target(name: "CraftWindowsBridge", linkerSettings: [
    .linkedLibrary("User32"), .linkedLibrary("Gdi32"),
]))
targets.append(.executableTarget(name: "CraftWindows", dependencies: ["CraftCore", "CraftWindowsBridge"]))
#endif

let package = Package(
    name: "ClickCraft",
    platforms: [.macOS(.v13)],
    products: products,
    targets: targets
)
