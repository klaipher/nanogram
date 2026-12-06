load("@rules_cc//cc:cc_test.bzl", "cc_test")
load("@rules_cc//cc:objc_library.bzl", "objc_library")

# A census of the malloc heap for the short log (iOS only). See PublicHeaders/HeapCensus/HeapCensus.h.
objc_library(
    name = "HeapCensus",
    enable_modules = True,
    module_name = "HeapCensus",
    srcs = glob([
        "Sources/*.c",
    ]),
    hdrs = glob([
        "PublicHeaders/**/*.h",
    ]),
    includes = [
        "PublicHeaders",
    ],
    visibility = [
        "//visibility:public",
    ],
)

# Host (macOS) test: a class's instances, raw blocks and blocks that point into the test binary are found and named
# while two threads allocate. Run with `bazel test //submodules/HeapCensus:HeapCensusTests`.
cc_test(
    name = "HeapCensusTests",
    srcs = [
        "PublicHeaders/HeapCensus/HeapCensus.h",
        "Sources/HeapCensus.c",
        "Tests/HeapCensusTests.c",
    ],
    copts = [
        "-std=c11",
        "-Isubmodules/HeapCensus/PublicHeaders",
    ],
    linkopts = [
        "-lobjc",
    ],
)
