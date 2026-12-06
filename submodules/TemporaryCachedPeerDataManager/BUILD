load("@build_bazel_rules_swift//swift:swift.bzl", "swift_library", "swift_test")

swift_library(
    name = "TemporaryCachedPeerDataManager",
    module_name = "TemporaryCachedPeerDataManager",
    srcs = glob([
        "Sources/**/*.swift",
    ]),
    copts = [
        "-warnings-as-errors",
    ],
    deps = [
        "//submodules/TelegramStringFormatting:TelegramStringFormatting",
        "//submodules/SSignalKit/SwiftSignalKit:SwiftSignalKit",
        "//submodules/TelegramCore:TelegramCore",
        "//submodules/Postbox:Postbox",
    ],
    visibility = [
        "//visibility:public",
    ],
)

# Host (macOS) test of the online count's polling rules, which need only Foundation and SwiftSignalKit.
# Run with `./build-input/bazel-9.3.3-darwin-arm64 test //submodules/TemporaryCachedPeerDataManager:TemporaryCachedPeerDataManagerHostTests`.
swift_test(
    name = "TemporaryCachedPeerDataManagerHostTests",
    srcs = [
        "Sources/RecentOnlinePolling.swift",
        "Tests/RecentOnlinePollingTests.swift",
    ],
    copts = [
        "-warnings-as-errors",
    ],
    deps = [
        "//submodules/SSignalKit/SwiftSignalKit:SwiftSignalKit",
    ],
)
