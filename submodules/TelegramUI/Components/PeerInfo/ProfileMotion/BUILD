load("@build_bazel_rules_swift//swift:swift.bzl", "swift_library")
load("@build_bazel_rules_apple//apple:ios.bzl", "ios_unit_test")
load("@build_bazel_rules_apple//apple/testing/default_runner:ios_test_runner.bzl", "ios_test_runner")
load("//build-system/bazel-utils:test_simulator.bzl", "TEST_SIMULATOR_DEVICE", "TEST_SIMULATOR_OS")

swift_library(
    name = "ProfileMotion",
    module_name = "ProfileMotion",
    srcs = glob([
        "Sources/**/*.swift",
    ]),
    copts = [
        "-warnings-as-errors",
    ],
    deps = [
        "//submodules/Display",
        "//submodules/TelegramUI/Components/PeerInfo/ProfileModel",
    ],
    visibility = [
        "//visibility:public",
    ],
)

swift_library(
    name = "ProfileMotionTestsLib",
    testonly = True,
    srcs = glob([
        "Tests/**/*.swift",
    ]),
    deps = [
        ":ProfileMotion",
        "//submodules/Display",
        "//submodules/TelegramUI/Components/PeerInfo/ProfileModel",
        "//submodules/TelegramUI/Components/CoreList",
    ],
)

ios_test_runner(
    name = "ProfileMotionTestRunner",
    device_type = TEST_SIMULATOR_DEVICE,
    os_version = TEST_SIMULATOR_OS,
)

ios_unit_test(
    name = "ProfileMotionTests",
    minimum_os_version = "26.0",
    runner = ":ProfileMotionTestRunner",
    deps = [
        ":ProfileMotionTestsLib",
    ],
    visibility = [
        "//visibility:public",
    ],
)
