// swift-tools-version: 6.2
// SPDX-License-Identifier: GPL-3.0-or-later
import PackageDescription

let package = Package(
    name: "SDSMAN",
    platforms: [.macOS(.v26)],
    targets: [
        .target(name: "SDSCore"),
        .executableTarget(name: "SDSMAN", dependencies: ["SDSCore"]),
        .testTarget(name: "SDSCoreTests", dependencies: ["SDSCore", "SDSMAN"]),
    ]
)
