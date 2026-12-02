load("@build_bazel_rules_swift//swift:swift.bzl", "swift_library")
load("@build_bazel_rules_apple//apple:ios.bzl", "ios_application", "ios_unit_test")
load("//build-system/bazel-utils:plist_fragment.bzl", "plist_fragment")
load("@build_bazel_rules_apple//apple/testing/default_runner:ios_test_runner.bzl", "ios_test_runner")
load("//build-system/bazel-utils:test_simulator.bzl", "TEST_SIMULATOR_DEVICE", "TEST_SIMULATOR_OS")

swift_library(
    name = "MediaGrid",
    module_name = "MediaGrid",
    srcs = glob(["Sources/**/*.swift"]),
    deps = [
        "//submodules/TelegramUI/Components/CoreList:CoreList",
    ],
    visibility = [
        "//visibility:public",
    ],
)


# The rest of Tests/ runs in the xcodegen project (CLAUDE.md); this target runs the VoiceOver tests through Make.py.
swift_library(
    name = "MediaGridAccessibilityTestsLib",
    testonly = True,
    srcs = [
        "Tests/MediaGridAccessibilityTests.swift",
        "Tests/TestDataSource.swift",
    ],
    deps = [
        ":MediaGrid",
        "//submodules/TelegramUI/Components/CoreList:CoreList",
    ],
)

# The grid's views need a window, and a window in a logic test traps when the process exits, so the tests run in a bare
# host app (which links MediaGrid; the test bundle uses its copy).
swift_library(
    name = "MediaGridTestHostLib",
    testonly = True,
    srcs = [
        "TestHost/MediaGridTestHost.swift",
    ],
    deps = [
        ":MediaGrid",
    ],
)

plist_fragment(
    name = "MediaGridTestHostInfoPlist",
    extension = "plist",
    template = """
    <key>CFBundleIdentifier</key>
    <string>org.telegram.MediaGridTestHost</string>
    <key>CFBundleName</key>
    <string>MediaGridTestHost</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>UILaunchScreen</key>
    <dict/>
    <key>UIApplicationSceneManifest</key>
    <dict>
        <key>UIApplicationSupportsMultipleScenes</key>
        <false/>
        <key>UISceneConfigurations</key>
        <dict>
            <key>UIWindowSceneSessionRoleApplication</key>
            <array>
                <dict>
                    <key>UISceneConfigurationName</key>
                    <string>Default</string>
                    <key>UISceneDelegateClassName</key>
                    <string>SceneDelegate</string>
                </dict>
            </array>
        </dict>
    </dict>
    """
)

ios_application(
    name = "MediaGridTestHost",
    testonly = True,
    bundle_id = "org.telegram.MediaGridTestHost",
    families = ["iphone"],
    minimum_os_version = "26.0",
    infoplists = [":MediaGridTestHostInfoPlist"],
    deps = [
        "//Tests/Common:Main",
        ":MediaGridTestHostLib",
    ],
)

# The runner MUST pin a real device/OS: the default runner picks an invalid
# device and the test process exits 15.
ios_test_runner(
    name = "MediaGridAccessibilityTestRunner",
    device_type = TEST_SIMULATOR_DEVICE,
    os_version = TEST_SIMULATOR_OS,
)

ios_unit_test(
    name = "MediaGridAccessibilityTests",
    minimum_os_version = "26.0",
    runner = ":MediaGridAccessibilityTestRunner",
    test_host = ":MediaGridTestHost",
    deps = [
        ":MediaGridAccessibilityTestsLib",
    ],
)
