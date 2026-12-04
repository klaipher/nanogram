load("@rules_cc//cc:cc_library.bzl", "cc_library")
load("@rules_cc//cc:cc_test.bzl", "cc_test")
load("@rules_cc//cc:objc_library.bzl", "objc_library")

quickjs_copts = [
    "-O2",
    "-w",
    "-D_GNU_SOURCE",
    # Fork change 12 (VENDOR.md): no dumps, in every configuration (the fork also needs TELEGRAM_QJS_ENABLE_DUMPS for
    # them). `-DQUICKJS_NG_BUILD` stays out: it only matters on Windows (VENDOR.md).
    "-DQJS_DISABLE_DUMPS",
    "-Ithird-party/quickjs-ng/include",
    "-Ithird-party/quickjs-ng/quickjs",
]

cc_library(
    name = "quickjs",
    srcs = [
        "quickjs/quickjs.c",
        "quickjs/dtoa.c",
        "quickjs/libregexp.c",
        "quickjs/libunicode.c",
        "shim/qjs_shim.c",
    ] + glob(["quickjs/*.h"]),
    hdrs = [
        "quickjs/quickjs.h",
        "include/qjs_shim.h",
    ],
    includes = [
        "include",
        "quickjs",
    ],
    copts = quickjs_copts,
    visibility = ["//visibility:public"],
)

objc_library(
    name = "CQuickJS",
    module_name = "CQuickJS",
    enable_modules = True,
    hdrs = [
        "quickjs/quickjs.h",
        "include/qjs_shim.h",
    ],
    includes = [
        "include",
        "quickjs",
    ],
    deps = [":quickjs"],
    visibility = ["//visibility:public"],
)

cc_test(
    name = "QuickJSSmokeTests",
    srcs = ["tests/quickjs_smoke_test.c"],
    copts = quickjs_copts,
    deps = [":quickjs"],
)

# The fork's host API (klaipher/quickjs `nanogram`, its NANOGRAM-CHANGES.md; the numbered changes 3-10, 12 and 13 of
# VENDOR.md): host auto-init properties, class prototypes on first use, string access, a host-class global object, host
# time and randomness, a host hook at the memory limit, the host's stop, no dumps without an explicit opt-in, a class
# constructor patched only into reserved bytecode (change 13, Telegram-iOS 13.5's; upstream since TelegramMessenger/quickjs
# 4d92d1a, in the fork's base since 2e9ba705); and
# upstream's regression programs (tests/upstream/, run as modules from the runfiles). The test file is Telegram-iOS 13.5's.
cc_test(
    name = "QuickJSHostTests",
    srcs = ["tests/quickjs_host_test.c"],
    copts = quickjs_copts,
    data = glob(["tests/upstream/*.js"]),
    deps = [":quickjs"],
)

# Published triggers for memory-safety bugs reachable from a message widget's script (the fixes come with the fork's base,
# TelegramMessenger/quickjs b526a817, now fbc91d85). Also run it
# with --features=asan: the use-after-free cases only show under AddressSanitizer.
cc_test(
    name = "QuickJSSecurityTests",
    srcs = ["tests/quickjs_security_test.c"],
    copts = quickjs_copts,
    deps = [":quickjs"],
)

# The sources :quickjs compiles, for WidgetRuntime's no-I/O scan (NoIOScanTests).
filegroup(
    name = "ScanSources",
    testonly = True,
    srcs = [
        "quickjs/quickjs.c",
        "quickjs/dtoa.c",
        "quickjs/libregexp.c",
        "quickjs/libunicode.c",
        "shim/qjs_shim.c",
    ] + glob(["quickjs/*.h", "include/*.h"]),
    visibility = ["//submodules/TelegramUI/Components/MessageWidget/WidgetRuntime:__pkg__"],
)
