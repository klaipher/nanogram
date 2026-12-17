load("@build_bazel_rules_swift//swift:swift.bzl", "swift_library")
load("@build_bazel_rules_apple//apple:ios.bzl", "ios_unit_test")
load("@build_bazel_rules_apple//apple/testing/default_runner:ios_test_runner.bzl", "ios_test_runner")
load("//build-system/bazel-utils:test_simulator.bzl", "TEST_SIMULATOR_DEVICE", "TEST_SIMULATOR_OS")

swift_library(
    name = "DebugSettingsUI",
    module_name = "DebugSettingsUI",
    srcs = glob([
		"Sources/**/*.swift",
    ]),
    copts = [
        "-warnings-as-errors",
    ],
    deps = [
        "//submodules/BuildConfig:BuildConfig",
        "//submodules/CrashReporting:CrashReporting",
        "//submodules/DiskWriteAccounting",
        "//submodules/AsyncDisplayKit:AsyncDisplayKit",
        "//submodules/SSignalKit/SwiftSignalKit:SwiftSignalKit",
        "//submodules/Display:Display",
        "//submodules/TelegramCore:TelegramCore",
        "//submodules/MtProtoKit:MtProtoKit",
        "//submodules/TelegramPresentationData:TelegramPresentationData",
        "//submodules/TelegramUIPreferences:TelegramUIPreferences",
        "//submodules/ItemListUI:ItemListUI",
        "//submodules/PresentationDataUtils:PresentationDataUtils",
        "//submodules/OverlayStatusController:OverlayStatusController",
        "//submodules/UndoUI:UndoUI",
        "//submodules/ContextUI:ContextUI",
        "//submodules/AccountContext:AccountContext",
        "//submodules/TelegramUI/Components/MessageWidget/MessageWidget",
        "//submodules/TelegramUI/Components/MessageWidget/MessageWidgetStress",
        # Debug Settings ▸ "Widget extension self-test".
        "//submodules/TelegramUI/Components/MessageWidget/WidgetExtensionProtocol",
        "//submodules/TelegramUI/Components/MessageWidget/WidgetRuntimeExtension:WidgetRuntimeExtensionLib",
        "//submodules/AppBundle:AppBundle",
        "//submodules/GZip:GZip",
        "//third-party/ZipArchive:ZipArchive",
        "//submodules/Utils/DarwinDirStat",
        "//submodules/InAppPurchaseManager:InAppPurchaseManager",
        "//submodules/TelegramVoip",
        "//submodules/ComponentFlow",
        "//submodules/TelegramUI/Components/AlertComponent",
        "//submodules/TelegramUI/Components/AlertComponent/AlertCheckComponent",
        "//submodules/TelegramUI/Components/AlertComponent/AlertInputFieldComponent",
        "//submodules/WalletContext",
        "//submodules/CpuProfiler:CpuProfiler",
        "//submodules/EnergyNumbers:EnergyNumbers",
        "//submodules/WatchReport:WatchReport",
        "//submodules/MediaCapabilities:MediaCapabilities",
        "//submodules/TelegramUI/Components/MediaEditor/ImageObjectSeparation",
        "//submodules/TelegramUI/Components/MediaEditor/ImageInpainting",
        "//submodules/TelegramUI/Components/FaceScanScreen",
        "//submodules/TelegramUI/Components/Chat/ChatInputDictation",
        "//submodules/TelegramUI/Components/Chat/ChatInputDictationEngine",
        "//submodules/TelegramUI/Components/Chat/ChatMessageLocalTranscription",
    ],
    visibility = [
        "//visibility:public",
    ],
)

swift_library(
    name = "DebugSettingsUITestsLib",
    testonly = True,
    srcs = glob([
        "Tests/**/*.swift",
    ]),
    # The module's sources, read by DebugLogExportTests to check that no export sends to a fixed chat.
    data = glob([
        "Sources/**/*.swift",
    ]),
    deps = [
        ":DebugSettingsUI",
        "//submodules/SSignalKit/SwiftSignalKit:SwiftSignalKit",
        "//third-party/ZipArchive:ZipArchive",
        "//submodules/TelegramCore:TelegramCore",
        "//submodules/TelegramPresentationData:TelegramPresentationData",
        "//submodules/TelegramUIPreferences:TelegramUIPreferences",
        "//submodules/TelegramUI/Components/Chat/ChatInputDictationEngine",
        "//submodules/WatchReport:WatchReport",
    ],
)

# The runner MUST pin a real device/OS: the default runner picks an invalid
# device and the test process exits 15.
ios_test_runner(
    name = "DebugSettingsUITestRunner",
    device_type = TEST_SIMULATOR_DEVICE,
    os_version = TEST_SIMULATOR_OS,
)

ios_unit_test(
    name = "DebugSettingsUITests",
    minimum_os_version = "26.0",
    runner = ":DebugSettingsUITestRunner",
    deps = [
        ":DebugSettingsUITestsLib",
    ],
)
