// swift-tools-version:5.5

import PackageDescription

let package = Package(
    name: "MTProtoRustEngine",
    platforms: [.macOS(.v10_13)],
    products: [
        .library(
            name: "MTProtoRustEngine",
            targets: ["MTProtoRustEngine", "MTProtoRustEngineMapping"]),
    ],
    dependencies: [
        .package(name: "SharedCore", path: "../../../../packages/SharedCore"),
        .package(name: "RustLibraries", path: "../../../../packages/RustLibraries"),
    ],
    targets: [
        .target(
            name: "MTProtoRustEngineMapping",
            dependencies: [],
            path: "Sources/MTProtoRustEngineMapping"),
        .target(
            name: "MTProtoRustEngine",
            dependencies: [
                .product(name: "NanogramRustFFI", package: "RustLibraries", condition: nil),
                "MTProtoRustEngineMapping",
                .product(name: "SharedCore", package: "SharedCore"),
            ],
            path: "Sources/MTProtoRustEngine"),
        .testTarget(
            name: "MTProtoRustEngineMappingTests",
            dependencies: ["MTProtoRustEngineMapping"],
            path: "Tests/MTProtoRustEngineMappingTests"),
        .testTarget(
            name: "MTProtoRustEngineTests",
            dependencies: [
                "MTProtoRustEngine",
                .product(name: "NanogramRustFFI", package: "RustLibraries", condition: nil),
                "MTProtoRustEngineMapping",
                .product(name: "SharedCore", package: "SharedCore"),
            ],
            path: "Tests/MTProtoRustEngineTests"),
    ]
)
