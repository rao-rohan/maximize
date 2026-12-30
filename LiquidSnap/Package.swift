// swift-tools-version:5.10
import PackageDescription

var targets: [Target] = [
    .target(name: "SnapCore"),
    .testTarget(name: "SnapCoreTests", dependencies: ["SnapCore"]),
]

// SnapCore has no Apple-framework dependency, so its tests also run on Linux.
#if os(macOS)
targets.append(.executableTarget(name: "HandoffSpike", dependencies: ["SnapCore"]))
#endif

let package = Package(name: "LiquidSnap", platforms: [.macOS(.v14)], targets: targets)
