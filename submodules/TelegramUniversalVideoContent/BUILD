load("@build_bazel_rules_swift//swift:swift.bzl", "swift_library", "swift_test")

swift_library(
    name = "TelegramUniversalVideoContent",
    module_name = "TelegramUniversalVideoContent",
    srcs = glob([
        "Sources/**/*.swift",
    ]),
    copts = [
        "-warnings-as-errors",
    ],
    deps = [
        "//submodules/AsyncDisplayKit:AsyncDisplayKit",
        "//submodules/Display:Display",
        "//submodules/Postbox:Postbox",
        "//submodules/TelegramCore:TelegramCore",
        "//submodules/SSignalKit/SwiftSignalKit:SwiftSignalKit",
        "//submodules/MediaPlayer:UniversalMediaPlayer",
        "//submodules/AccountContext:AccountContext",
        "//submodules/TelegramPresentationData:TelegramPresentationData",
        "//submodules/PhotoResources:PhotoResources",
        "//submodules/LegacyComponents:LegacyComponents",
        "//submodules/RadialStatusNode:RadialStatusNode",
        "//submodules/AppBundle:AppBundle",
        "//submodules/Utils/RangeSet:RangeSet",
        "//submodules/CrashReporting:CrashReporting",
        "//submodules/HLSPlayback:HLSPlayback",
    ],
    visibility = [
        "//visibility:public",
    ],
)

# Exercise the two player callbacks with a deterministic clock on the host.
swift_test(
    name = "HLSNativePlaybackMetricsTests",
    srcs = [
        "Sources/HLSNative/HLSNativePlaybackMetrics.swift",
        "Tests/HLSNativePlaybackMetricsTests.swift",
    ],
    copts = ["-warnings-as-errors"],
    deps = ["//submodules/HLSPlayback:HLSPlayback"],
)

swift_test(
    name = "VideoReadRangeTests",
    srcs = [
        "Sources/VideoReadRange.swift",
        "Tests/VideoReadRangeTests.swift",
    ],
    copts = ["-warnings-as-errors"],
)
