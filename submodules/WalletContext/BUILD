load("@build_bazel_rules_swift//swift:swift.bzl", "swift_library")
load("@build_bazel_rules_apple//apple:ios.bzl", "ios_unit_test")
load("@build_bazel_rules_apple//apple/testing/default_runner:ios_test_runner.bzl", "ios_test_runner")
load("//build-system/bazel-utils:test_simulator.bzl", "TEST_SIMULATOR_DEVICE", "TEST_SIMULATOR_OS")

swift_library(
    name = "WalletContext",
    module_name = "WalletContext",
    srcs = glob([
        "Sources/**/*.swift",
    ]),
    copts = [
        "-warnings-as-errors",
        "-enable-testing",
    ],
    deps = [
      "//third-party/wallet-engine:WalletEngineFFI",
      "//submodules/SSignalKit/SwiftSignalKit",
      "//submodules/TelegramCore",
      "//submodules/TelegramUIPreferences",
      "//submodules/WalletBackupCrypto",
      "//submodules/PasscodeCore",
    ],
    visibility = [
        "//visibility:public",
    ],
)

swift_library(
    name = "WalletCardStickersTestsLib",
    testonly = True,
    srcs = ["Tests/WalletCardStickersTests.swift"],
    deps = [":WalletContext", "//submodules/TelegramCore"],
)

ios_test_runner(
    name = "WalletCardStickersTestRunner",
    device_type = TEST_SIMULATOR_DEVICE,
    os_version = TEST_SIMULATOR_OS,
)

ios_unit_test(
    name = "WalletCardStickersTests",
    minimum_os_version = "26.0",
    runner = ":WalletCardStickersTestRunner",
    deps = [":WalletCardStickersTestsLib"],
)

swift_library(
    name = "WalletStateRetryPolicyTestsLib",
    testonly = True,
    srcs = ["Tests/WalletStateRetryPolicyTests.swift"],
    deps = [":WalletContext"],
)

ios_unit_test(
    name = "WalletStateRetryPolicyTests",
    minimum_os_version = "26.0",
    runner = ":WalletCardStickersTestRunner",
    deps = [":WalletStateRetryPolicyTestsLib"],
)

swift_library(
    name = "WalletWidgetCallsTestsLib",
    testonly = True,
    srcs = ["Tests/WalletWidgetCallsTests.swift", "Tests/WalletGiftOnchainSaleTests.swift", "Tests/WalletTransactionPresentationIdTests.swift", "Tests/WalletStakingTests.swift"],
    deps = [":WalletContext", "//submodules/TelegramCore", "//third-party/wallet-engine:WalletEngineFFI"],
)

ios_unit_test(
    name = "WalletWidgetCallsTests",
    minimum_os_version = "26.0",
    runner = ":WalletCardStickersTestRunner",
    deps = [":WalletWidgetCallsTestsLib"],
)

swift_library(
    name = "WalletRequestMemoryTestsLib",
    testonly = True,
    srcs = ["Tests/WalletRequestMemoryTests.swift"],
    deps = [":WalletContext"],
)

ios_unit_test(
    name = "WalletRequestMemoryTests",
    minimum_os_version = "26.0",
    runner = ":WalletCardStickersTestRunner",
    deps = [":WalletRequestMemoryTestsLib"],
)

swift_library(
    name = "WalletConfigurationTestsLib",
    testonly = True,
    srcs = ["Tests/WalletConfigurationTests.swift"],
    deps = [":WalletContext", "//submodules/TelegramCore"],
)

ios_unit_test(
    name = "WalletConfigurationTests",
    minimum_os_version = "26.0",
    runner = ":WalletCardStickersTestRunner",
    deps = [":WalletConfigurationTestsLib"],
)
