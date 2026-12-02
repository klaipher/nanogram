// swift-tools-version:5.5
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
    name: "TelegramMediaPlayer",
    platforms: [.macOS(.v10_13)],
    products: [
        // Products define the executables and libraries a package produces, and make them visible to other packages.
        .library(
            name: "TelegramMediaPlayer",
            targets: ["TelegramMediaPlayer"]),
    ],
    dependencies: [
        .package(name: "SharedCore", path: "../../../../packages/SharedCore"),
        .package(name: "DiskWriteAccounting", path: "../DiskWriteAccounting"),
        .package(name: "FFMpegBinding", path: "../FFMpegBinding"),
        .package(name: "MediaCapabilities", path: "../MediaCapabilities"),
        .package(name: "YuvConversion", path: "../YuvConversion"),
        // Nanogram: the Mac's own RingBuffer package (this repo's RingBuffer has no Package.swift).
        .package(name: "RingBuffer", path: "../../../../packages/RingBuffer"),

        // Dependencies declare other packages that this package depends on.
        // .package(url: /* package url */, from: "1.0.0"),
    ],
    targets: [
        // Targets are the basic building blocks of a package. A target can define a module or a test suite.
        // Targets can depend on other targets in this package, and on products in packages this package depends on.
        .target(
            name: "TelegramMediaPlayer",
            dependencies: [.product(name: "SharedCore", package: "SharedCore"),
                           .product(name: "DiskWriteAccounting", package: "DiskWriteAccounting", condition: nil),
                           .product(name: "FFMpegBinding", package: "FFMpegBinding", condition: nil),
                           .product(name: "MediaCapabilities", package: "MediaCapabilities", condition: nil),
                           .product(name: "YuvConversion", package: "YuvConversion", condition: nil),
                           .product(name: "RingBuffer", package: "RingBuffer", condition: nil),
            ],
            path: "Sources",
            exclude: ["MediaPlayer.swift",
                      "MediaPlayerScrubbingNode.swift",
                      "MediaPlayerTimeTextNode.swift",
                      "MediaPlayerNode.swift",
                      "MediaPlayerAudioRenderer.swift",
                      "MediaPlayerFramePreview.swift",
                      "VideoPlayerProxy.swift",
                      "ChunkMediaPlayerV2.swift",
                      "ChunkMediaPlayerDirectFetchSourceImpl.swift",
                      "MediaPlayerStatusGeneration.swift",
                      "ChunkMediaPlayerVideoRecovery.swift",
                      "MediaPlayerAudioFeatureTap.swift"
                     ]),
        .testTarget(
            name: "TelegramMediaPlayerTests",
            dependencies: [.target(name: "TelegramMediaPlayer"),
                           .product(name: "DiskWriteAccounting", package: "DiskWriteAccounting", condition: nil),
                           .product(name: "SharedCore", package: "SharedCore"),
                           .product(name: "FFMpegBinding", package: "FFMpegBinding", condition: nil)],
            path: "Tests",
            exclude: ["ChunkMediaPlayerV2LoopTests.swift", "ChunkMediaPlayerV2BackgroundTests.swift", "FFMpegLookaheadFileAccessTests.swift", "MediaPlayerStatusGenerationTests.swift", "ChunkMediaPlayerVideoRecoveryTests.swift", "ChunkMediaPlayerV2LiveSourceTests.swift", "MediaPlayerAudioFeatureTapTests.swift", "FFMpegSeekBoundsTests.swift", "UniversalSoftwareVideoSourceStartTests.swift"],
            resources: [.process("Resources")],
            linkerSettings: [
                .unsafeFlags([
                    "-L../../../../core-xprojects/ffmpeg/build/ffmpeg/lib",
                    "-L../../../../core-xprojects/libvpx/build/libvpx/lib",
                    "-L../../../../core-xprojects/libopus/build/libopus/lib",
                    "-L../../../../core-xprojects/dav1d/build/dav1d/lib",
                    "-lavformat", "-lavcodec", "-lswresample", "-lavutil", "-lvpx", "-lopus", "-ldav1d",
                    "-lz", "-lbz2", "-liconv",
                ]),
                .linkedFramework("VideoToolbox"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("Accelerate"),
                .linkedFramework("AVFoundation"),
            ]),
    ]
)
