load("@build_bazel_rules_swift//swift:swift.bzl", "swift_library")
load("@build_bazel_rules_apple//apple:ios.bzl", "ios_unit_test")
load("@build_bazel_rules_apple//apple/testing/default_runner:ios_test_runner.bzl", "ios_test_runner")
load("//build-system/bazel-utils:test_simulator.bzl", "TEST_SIMULATOR_DEVICE", "TEST_SIMULATOR_OS")

load("//build-system/bazel-utils:swift_strict.bzl", "strict_swift_library")

strict_swift_library(
    name = "ImmediateVideoRendering",
    module_name = "ImmediateVideoRendering",
    srcs = glob(["Sources/**/*.swift"]),
    deps = [],
    visibility = ["//visibility:public"],
)

swift_library(
    name = "ImmediateVideoRenderingTestsLib",
    testonly = True,
    srcs = glob(["Tests/**/*.swift"]),
    deps = [
        ":ImmediateVideoRendering",
    ],
)

ios_test_runner(
    name = "ImmediateVideoRenderingTestRunner",
    device_type = TEST_SIMULATOR_DEVICE,
    os_version = TEST_SIMULATOR_OS,
)

ios_unit_test(
    name = "ImmediateVideoRenderingTests",
    minimum_os_version = "26.0",
    runner = ":ImmediateVideoRenderingTestRunner",
    deps = [":ImmediateVideoRenderingTestsLib"],
)
