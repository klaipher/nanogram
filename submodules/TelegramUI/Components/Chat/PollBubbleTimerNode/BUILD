load("@build_bazel_rules_swift//swift:swift.bzl", "swift_library")
load("@build_bazel_rules_apple//apple:ios.bzl", "ios_unit_test")
load("@build_bazel_rules_apple//apple/testing/default_runner:ios_test_runner.bzl", "ios_test_runner")
load("//build-system/bazel-utils:test_simulator.bzl", "TEST_SIMULATOR_DEVICE", "TEST_SIMULATOR_OS")

swift_library(
    name = "PollBubbleTimerNode",
    module_name = "PollBubbleTimerNode",
    srcs = glob([
        "Sources/**/*.swift",
    ]),
    copts = [
        "-warnings-as-errors",
    ],
    deps = [
        "//submodules/AsyncDisplayKit",
        "//submodules/Display",
        "//submodules/TelegramPresentationData",
    ],
    visibility = [
        "//visibility:public",
    ],
)

swift_library(
    name = "PollBubbleTimerNodeTestsLib",
    testonly = True,
    srcs = glob([
        "Tests/**/*.swift",
    ]),
    deps = [
        ":PollBubbleTimerNode",
    ],
)

ios_test_runner(
    name = "PollBubbleTimerNodeTestRunner",
    device_type = TEST_SIMULATOR_DEVICE,
    os_version = TEST_SIMULATOR_OS,
)

ios_unit_test(
    name = "PollBubbleTimerNodeTests",
    minimum_os_version = "26.0",
    runner = ":PollBubbleTimerNodeTestRunner",
    deps = [
        ":PollBubbleTimerNodeTestsLib",
    ],
    visibility = [
        "//visibility:public",
    ],
)
