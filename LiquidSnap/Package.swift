// swift-tools-version:5.10
import Foundation
import PackageDescription

// The automated runs move real windows and make and delete files, so they are only in a build made
// for them: LIQUIDSNAP_DRIVE=1 swift build -c release
let withDrivers = ProcessInfo.processInfo.environment["LIQUIDSNAP_DRIVE"] == "1"

var targets: [Target] = [
    .target(name: "SnapCore"),
    .testTarget(name: "SnapCoreTests", dependencies: ["SnapCore"]),
]

// SnapCore has no Apple-framework dependency, so its tests also run on Linux.
#if os(macOS)
targets.append(.executableTarget(name: "LiquidSnap", dependencies: ["SnapCore"], exclude: withDrivers ? [] : ["Testing"],
                                 swiftSettings: withDrivers ? [.define("DRIVE")] : []))
#endif

let package = Package(name: "LiquidSnap", platforms: [.macOS(.v14)], targets: targets)
