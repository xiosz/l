// swift-tools-version: 6.2
// SPDX-License-Identifier: GPL-3.0-only
import PackageDescription

let package = Package(
    name: "AweCore",
    defaultLocalization: "zh-Hans",
    platforms: [.iOS(.v26)],
    products: [.library(name: "AweCore", targets: ["AweCore"])],
    targets: [
        .target(name: "AweCore", resources: [.process("Resources")], swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "AweCoreTests", dependencies: ["AweCore"], swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
