load("@build_bazel_rules_swift//swift:swift.bzl", "swift_library")
load("@build_bazel_rules_apple//apple:ios.bzl", "ios_unit_test")
load("@build_bazel_rules_apple//apple/testing/default_runner:ios_test_runner.bzl", "ios_test_runner")
load(":test_shards.bzl", "TELEGRAM_CORE_TEST_SHARDS")
load("//build-system/bazel-utils:sharded_ios_unit_test.bzl", "sharded_ios_unit_test")
load("//build-system/bazel-utils:test_simulator.bzl", "TEST_SIMULATOR_DEVICE", "TEST_SIMULATOR_OS")

swift_library(
    name = "TelegramCore",
    module_name = "TelegramCore",
    # Sources/**/SwiftPMGenerated holds the SwiftPM copy of the Lean core's Swift bindings
    # (SyncCore/generate-swiftpm.sh); Bazel uses the copy it generates itself.
    srcs = glob(
        ["Sources/**/*.swift"],
        exclude = ["Sources/**/SwiftPMGenerated/**"],
    ) + ["//submodules/TelegramCore/SyncCore:SyncCoreBindingsSwift"],
    copts = [
        "-warnings-as-errors",
        "-DTELEGRAM_NEWS_FEED_API",
        "-DTELEGRAM_BOT_PROFILE_WIDGET_API",
    ],
    deps = [
        "//submodules/TelegramCore/SyncCore:LeanSyncCoreC",
        "//submodules/TelegramApi:TelegramApi",
        "//submodules/MtProtoKit:MtProtoKit",
        "//submodules/MediaPreuploadRegistry:MediaPreuploadRegistry",
        "//submodules/WebProxyTransport:WebProxyTransport",
        "//submodules/SSignalKit/SwiftSignalKit:SwiftSignalKit",
        "//submodules/Postbox:Postbox",
        "//submodules/CloudData:CloudData",
        "//submodules/EncryptionProvider:EncryptionProvider",
        "//submodules/CryptoUtils:CryptoUtils",
        "//submodules/NetworkLogging:NetworkLogging",
        "//submodules/Reachability:Reachability",
        "//submodules/ManagedFile:ManagedFile",
        "//submodules/DiskWriteAccounting",
        "//submodules/Utils/RangeSet:RangeSet",
        "//submodules/Utils/DarwinDirStat",
        "//submodules/Emoji",
        "//submodules/TelegramCore/FlatBuffers",
        "//submodules/TelegramCore/FlatSerialization",
        "//submodules/MurMurHash32",
    ],
    visibility = [
        "//visibility:public",
    ],
)

swift_library(
    name = "TelegramCoreTestsLib",
    testonly = True,
    srcs = glob([
        "Tests/**/*.swift",
    ]) + ["//submodules/TelegramCore/SyncCore:SyncModelBindingsSwift"],
    copts = [
        "-DTELEGRAM_NEWS_FEED_API",
        "-DTELEGRAM_BOT_PROFILE_WIDGET_API",
    ],
    deps = [
        ":TelegramCore",
        # The Lean model server (SyncCore/Model/), for ServerModelDifferentialTests.
        "//submodules/TelegramCore/SyncCore:LeanSyncCoreC",
        "//submodules/TelegramCore/SyncCore:LeanSyncModelC",
        "//submodules/SSignalKit/SwiftSignalKit:SwiftSignalKit",
        "//submodules/TelegramApi:TelegramApi",
        "//submodules/Utils/RangeSet:RangeSet",
        "//submodules/MtProtoKit:MtProtoKit",
        "//submodules/Postbox:Postbox",
        "//submodules/WebProxyTransport:WebProxyTransport",
        "//submodules/DiskWriteAccounting:DiskWriteAccounting",
        # InstantPageButtonLinkStyleTests round-trips through the flatc-generated TelegramCore_* types.
        "//submodules/TelegramCore/FlatBuffers",
        "//submodules/TelegramCore/FlatSerialization",
    ],
)

ios_test_runner(
    name = "TelegramCoreTestRunner",
    device_type = TEST_SIMULATOR_DEVICE,
    os_version = TEST_SIMULATOR_OS,
)

# With the truth sessions' outbox steps on (M6b) the suites run about 13 minutes (old path) and over 15 (core path:
# TruthFlipTests' 200 default seeds alone take 9), past a long test's 900 s: eternal (3600 s). Run serially they took
# ~10.5 minutes, so every suite below is split into shards (`sharded_ios_unit_test`: one ios_unit_test per `test_filter`,
# a `test_suite` under the old name) that run in parallel simulators. The class lists are in test_shards.bzl, balanced from
# a test.log by tools/dev/test_shards.py; the last shard skips the others' classes, so a new class runs there.
sharded_ios_unit_test(
    name = "TelegramCoreTests",
    timeout = "eternal",
    minimum_os_version = "26.0",
    runner = ":TelegramCoreTestRunner",
    shards = TELEGRAM_CORE_TEST_SHARDS,
    deps = [
        ":TelegramCoreTestsLib",
    ],
    visibility = [
        "//visibility:public",
    ],
)

# One unsharded bundle of the same tests, for `--testFilter Class` (a bazel test filter does not narrow a shard).
ios_unit_test(
    name = "TelegramCoreTestsUnsharded",
    timeout = "eternal",
    minimum_os_version = "26.0",
    runner = ":TelegramCoreTestRunner",
    tags = ["manual"],
    deps = [
        ":TelegramCoreTestsLib",
    ],
)

# The same tests with every AccountStateManager on the Lean sync core's path (`useLeanSyncCore`, read from
# LEAN_SYNC_CORE by StateSyncFixture and the tests that build a manager themselves; LeanSyncCoreHostTests run only
# here), sharded like the old path. docs/superpowers/plans/2026-10-27-lean-sync-core-m2a/run-core-tests.sh runs it by class.
sharded_ios_unit_test(
    name = "TelegramCoreTestsLeanSyncCore",
    timeout = "eternal",
    minimum_os_version = "26.0",
    runner = ":TelegramCoreTestRunner",
    env = {
        "LEAN_SYNC_CORE": "1",
    },
    shards = TELEGRAM_CORE_TEST_SHARDS,
    deps = [
        ":TelegramCoreTestsLib",
    ],
)

ios_unit_test(
    name = "TelegramCoreTestsLeanSyncCoreUnsharded",
    timeout = "eternal",
    minimum_os_version = "26.0",
    runner = ":TelegramCoreTestRunner",
    env = {
        "LEAN_SYNC_CORE": "1",
    },
    tags = ["manual"],
    deps = [
        ":TelegramCoreTestsLib",
    ],
)

# The same tests on the one machine's host (`ios_lean_sync_core` 2, `SyncCoreHost2`; the one machine's phase B): the
# core path's environment, every gate on `LEAN_SYNC_CORE` as there, and StateSyncFixture builds every manager on the one
# machine (`LEAN_SYNC_ONE_MACHINE`). One class: `Make.py test --target //submodules/TelegramCore:TelegramCoreTestsOneMachine
# --testFilter <Class>`.
sharded_ios_unit_test(
    name = "TelegramCoreTestsOneMachine",
    timeout = "eternal",
    minimum_os_version = "26.0",
    runner = ":TelegramCoreTestRunner",
    env = {
        "LEAN_SYNC_CORE": "1",
        "LEAN_SYNC_ONE_MACHINE": "1",
    },
    shards = TELEGRAM_CORE_TEST_SHARDS,
    deps = [
        ":TelegramCoreTestsLib",
    ],
)

# Keep --testFilter on a single unfiltered bundle, matching the other two modes.
ios_unit_test(
    name = "TelegramCoreTestsOneMachineUnsharded",
    timeout = "eternal",
    minimum_os_version = "26.0",
    runner = ":TelegramCoreTestRunner",
    env = {
        "LEAN_SYNC_CORE": "1",
        "LEAN_SYNC_ONE_MACHINE": "1",
    },
    tags = ["manual"],
    deps = [
        ":TelegramCoreTestsLib",
    ],
)
