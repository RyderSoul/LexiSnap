// swift-tools-version: 6.0
import Foundation
import PackageDescription

let packageDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().path
let rustLibDir = "\(packageDir)/core/target/release"

let package = Package(
    name: "LexiSnap",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "LexiSnapBridge",
            targets: ["LexiSnapBridge"]
        ),
        .executable(
            name: "LexiSnapApp",
            targets: ["LexiSnapApp"]
        )
    ],
    targets: [
        .target(
            name: "CLexiSnapCore",
            path: "Sources/CLexiSnapCore",
            publicHeadersPath: "include"
        ),
        .target(
            name: "LexiSnapBridge",
            dependencies: ["CLexiSnapCore"],
            path: "Sources/LexiSnapBridge",
            linkerSettings: [
                .unsafeFlags(["\(rustLibDir)/liblexisnap_core.a"]),
                .linkedLibrary("sqlite3")
            ]
        ),
        .executableTarget(
            name: "LexiSnapApp",
            dependencies: ["LexiSnapBridge"],
            path: "Sources/LexiSnapApp",
            linkerSettings: [
                .unsafeFlags(["\(rustLibDir)/liblexisnap_core.a"]),
                .linkedLibrary("sqlite3"),
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("Carbon"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("Vision"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("ServiceManagement")
            ]
        ),
        .testTarget(
            name: "LexiSnapTests",
            dependencies: ["LexiSnapBridge"],
            path: "Tests/LexiSnapTests",
            linkerSettings: [
                .unsafeFlags(["\(rustLibDir)/liblexisnap_core.a"]),
                .linkedLibrary("sqlite3")
            ]
        )
    ]
)
