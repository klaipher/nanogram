load("@build_bazel_rules_swift//swift:swift.bzl", "swift_library")
load("@build_bazel_rules_apple//apple:ios.bzl", "ios_unit_test")
load("@build_bazel_rules_apple//apple/testing/default_runner:ios_test_runner.bzl", "ios_test_runner")
load("//build-system/bazel-utils:test_simulator.bzl", "TEST_SIMULATOR_DEVICE", "TEST_SIMULATOR_OS")

swift_library(
    name = "ChatMessageInteractiveMediaNode",
    module_name = "ChatMessageInteractiveMediaNode",
    srcs = glob([
        "Sources/**/*.swift",
    ]),
    copts = [
        "-warnings-as-errors",
    ],
    deps = [
        "//submodules/ShimmerEffect",
        "//submodules/AsyncDisplayKit",
        "//submodules/SSignalKit/SwiftSignalKit",
        "//submodules/Display",
        "//submodules/ComponentFlow",
        "//submodules/TelegramCore",
        "//submodules/TelegramPresentationData",
        "//submodules/TelegramUIPreferences",
        "//submodules/MediaPlayer:UniversalMediaPlayer",
        "//submodules/TextFormat",
        "//submodules/AccountContext",
        "//submodules/RadialStatusNode",
        "//submodules/StickerResources",
        "//submodules/PhotoResources",
        "//submodules/TelegramUniversalVideoContent",
        "//submodules/TelegramStringFormatting",
        "//submodules/GalleryUI",
        "//submodules/AnimatedStickerNode",
        "//submodules/TelegramAnimatedStickerNode",
        "//submodules/LocalMediaResources",
        "//submodules/WallpaperResources",
        "//submodules/ChatMessageInteractiveMediaBadge",
        "//submodules/ContextUI",
        "//submodules/InvisibleInkDustNode",
        "//submodules/TelegramUI/Components/ChatControllerInteraction",
        "//submodules/TelegramUI/Components/Stories/StoryContainerScreen",
        "//submodules/TelegramUI/Components/Chat/ChatMessageDateAndStatusNode",
        "//submodules/TelegramUI/Components/Chat/ChatHistoryEntry",
        "//submodules/TelegramUI/Components/Chat/ChatMessageItemCommon",
        "//submodules/TelegramUI/Components/WallpaperPreviewMedia",
        "//submodules/TelegramUI/Components/TextNodeWithEntities",
        "//submodules/TelegramUI/Components/Gifts/GiftItemComponent",
        "//submodules/Utils/RangeSet",
        "//submodules/MediaResources",
        "//submodules/UIKitRuntimeUtils",
        "//submodules/TelegramUI/Components/GlassBackgroundComponent",
    ],
    visibility = [
        "//visibility:public",
    ],
)

swift_library(
    name = "ChatMessageInteractiveMediaNodeTestsLib",
    testonly = True,
    srcs = glob([
        "Tests/**/*.swift",
    ]),
    deps = [
        ":ChatMessageInteractiveMediaNode",
    ],
)

ios_test_runner(
    name = "ChatMessageInteractiveMediaNodeTestRunner",
    device_type = TEST_SIMULATOR_DEVICE,
    os_version = TEST_SIMULATOR_OS,
)

ios_unit_test(
    name = "ChatMessageInteractiveMediaNodeTests",
    minimum_os_version = "26.0",
    runner = ":ChatMessageInteractiveMediaNodeTestRunner",
    deps = [
        ":ChatMessageInteractiveMediaNodeTestsLib",
    ],
    visibility = [
        "//visibility:public",
    ],
)
