load("@build_bazel_rules_apple//apple:resources.bzl", "apple_resource_group")
load("@rules_cc//cc:objc_library.bzl", "objc_library")

# Apple's iPhone PNG optimizer only handles 8-bit samples. Copy the packed
# images verbatim at their existing bundle-root paths, including @2x and @3x.
PACKED_PNGS = [
    "Resources/LegacyComponentsResources.bundle/CameraAutoFocusCrosshairs.png",
    "Resources/LegacyComponentsResources.bundle/CameraAutoFocusCrosshairs@2x.png",
    "Resources/LegacyComponentsResources.bundle/CameraAutoFocusCrosshairs@3x.png",
    "Resources/LegacyComponentsResources.bundle/CameraFocusCrosshairs.png",
    "Resources/LegacyComponentsResources.bundle/CameraFocusCrosshairs@2x.png",
    "Resources/LegacyComponentsResources.bundle/CameraFocusCrosshairs@3x.png",
    "Resources/LegacyComponentsResources.bundle/MediaGroupAll@2x.png",
    "Resources/LegacyComponentsResources.bundle/MediaGroupBurst@2x.png",
    "Resources/LegacyComponentsResources.bundle/ModernMediaEmptyAlbumIcon@2x.png",
    "Resources/LegacyComponentsResources.bundle/PhotoEditorCropCorners@2x.png",
    "Resources/LegacyComponentsResources.bundle/VideoRecordArrow@2x.png",
]

apple_resource_group(
    name = "LegacyComponentsResources",
    resources = glob([
        "Resources/LegacyComponentsResources.bundle/**/*",
    ], exclude = ["Resources/LegacyComponentsResources.bundle/**/.*"] + PACKED_PNGS),
    structured_resources = PACKED_PNGS,
    strip_structured_resources_prefixes = ["Resources/LegacyComponentsResources.bundle"],
    visibility = ["//visibility:public"],
)

filegroup(
    name = "LegacyComponentsAssets",
    srcs = glob(["LegacyImages.xcassets/**"]),
    visibility = ["//visibility:public"],
)


objc_library(
    name = "LegacyComponents",
    enable_modules = True,
    module_name = "LegacyComponents",
    srcs = glob([
        "Sources/*.m",
        "Sources/*.mm",
        "Sources/*.c",
        "Sources/*.cpp",
        "Sources/*.h",
    ]),
    hdrs = glob([
        "PublicHeaders/**/*.h",
    ]),
    copts = [
        "-Werror",
    ],
    includes = [
        "PublicHeaders",
    ],
    deps = [
        "//submodules/SSignalKit/SSignalKit:SSignalKit",
        "//submodules/AppBundle:AppBundle",
    ],
    sdk_frameworks = [
        "Foundation",
        "UIKIt",
        "QuickLook",
        # TGMediaPickerGalleryVideoItemView uses MPVolumeView; declared here so a test bundle that links this
        # library without the app's other MediaPlayer clients still resolves it.
        "MediaPlayer",
        "CoreMotion",
    ],
    weak_sdk_frameworks = [
        "Vision",
        "PhotosUI",
    ],
    visibility = [
        "//visibility:public",
    ],
)
