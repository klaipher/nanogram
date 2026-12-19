load("@rules_cc//cc:cc_test.bzl", "cc_test")

load("@rules_cc//cc:objc_library.bzl", "objc_library")

objc_library(
    name = "MonotonicTime",
    enable_modules = True,
    module_name = "MonotonicTime",
    srcs = glob([
        "Sources/*.m",
        "Sources/*.h",
    ], allow_empty=True),
    hdrs = glob([
        "PublicHeaders/**/*.h",
    ]),
    includes = [
        "PublicHeaders",
    ],
    sdk_frameworks = [
      "Foundation",
    ],
    visibility = [
        "//visibility:public",
    ],
)

cc_test(
    name = "DeviceUptimeTests",
    srcs = [
        "Sources/DeviceUptimeInternal.h",
        "Tests/DeviceUptimeTests.c",
    ],
    copts = ["-Werror=shorten-64-to-32"],
)
