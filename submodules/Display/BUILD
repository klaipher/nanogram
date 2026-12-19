load("@build_bazel_rules_swift//swift:swift.bzl", "swift_library")
load("@build_bazel_rules_apple//apple:ios.bzl", "ios_application", "ios_unit_test")
load("//build-system/bazel-utils:plist_fragment.bzl", "plist_fragment")
load("@build_bazel_rules_apple//apple/testing/default_runner:ios_test_runner.bzl", "ios_test_runner")
load("//build-system/bazel-utils:test_simulator.bzl", "TEST_SIMULATOR_DEVICE", "TEST_SIMULATOR_OS")
load("@rules_shell//shell:sh_binary.bzl", "sh_binary")

swift_library(
    name = "Display",
    module_name = "Display",
    srcs = glob([
        "Source/**/*.swift",
    ]),
    copts = [
        "-warnings-as-errors",
    ],
    deps = [
    	"//submodules/ObjCRuntimeUtils:ObjCRuntimeUtils",
    	"//submodules/UIKitRuntimeUtils:UIKitRuntimeUtils",
        "//submodules/AppBundle:AppBundle",
    	"//submodules/SSignalKit/SwiftSignalKit:SwiftSignalKit",
        "//submodules/Markdown:Markdown",
        "//submodules/AsyncDisplayKit:AsyncDisplayKit",
    ],
    visibility = [
        "//visibility:public",
    ],
)

swift_library(
    name = "DisplayTestsLib",
    testonly = True,
    srcs = glob([
        "Tests/**/*.swift",
    ], exclude = [
        "Tests/AccessibilityCollectorTests.swift",
        "Tests/CollectionIndexAccessibilityTests.swift",
        "Tests/TextLinkAccessibilityTests.swift",
        "Tests/WindowTouchReleaseStateTests.swift",
        "Tests/NavigationBarTransitionPutBackTests.swift",
    ]),
    deps = [
        ":Display",
    ],
)

# The ASDK accessibility collector (`_ASDisplayViewAccessiblity.mm`) driven through Display's nodes and ListView, and
# the tests that need a connected scene for touch handling or real didMoveToWindow callbacks.
swift_library(
    name = "DisplayAccessibilityTestsLib",
    testonly = True,
    srcs = [
        "Tests/AccessibilityCollectorTests.swift",
        "Tests/CollectionIndexAccessibilityTests.swift",
        "Tests/TextLinkAccessibilityTests.swift",
        "Tests/AccessibilityTextLinksTests.swift",
        "Tests/WindowTouchReleaseStateTests.swift",
        "Tests/NavigationBarTransitionPutBackTests.swift",
    ],
    deps = [
        ":Display",
        "//submodules/AsyncDisplayKit:AsyncDisplayKit",
        "//submodules/SSignalKit/SwiftSignalKit:SwiftSignalKit",
    ],
)

# The runner MUST pin a real device/OS: the default runner picks an invalid
# device and the test process exits 15.
ios_test_runner(
    name = "DisplayTestRunner",
    device_type = TEST_SIMULATOR_DEVICE,
    os_version = TEST_SIMULATOR_OS,
)

ios_unit_test(
    name = "DisplayTests",
    minimum_os_version = "26.0",
    runner = ":DisplayTestRunner",
    deps = [
        ":DisplayTestsLib",
    ],
    visibility = [
        "//visibility:public",
    ],
)

# ListView motion tests alone, so they run while other Display tests are mid-change.
swift_library(
    name = "ListViewMotionTestsLib",
    testonly = True,
    srcs = [
        "Tests/ListViewTransferVelocityTests.swift",
        "Tests/ListViewDeferredAccessibilityTests.swift",
    ],
    deps = [
        ":Display",
    ],
)

ios_unit_test(
    name = "ListViewMotionTests",
    minimum_os_version = "26.0",
    runner = ":DisplayTestRunner",
    deps = [
        ":ListViewMotionTestsLib",
    ],
)

# iPad layout rules (TabletLayoutRules.swift) and the iPad device profiles alone.
swift_library(
    name = "TabletLayoutTestsLib",
    testonly = True,
    srcs = [
        "Tests/TabletLayoutRulesTests.swift",
    ],
    deps = [
        ":Display",
    ],
)

ios_unit_test(
    name = "TabletLayoutTests",
    minimum_os_version = "26.0",
    runner = ":DisplayTestRunner",
    deps = [
        ":TabletLayoutTestsLib",
    ],
)

# iPad system-API rules (TabletSystemRules.swift) alone.
swift_library(
    name = "TabletSystemTestsLib",
    testonly = True,
    srcs = [
        "Tests/TabletSystemRulesTests.swift",
    ],
    deps = [
        ":Display",
    ],
)

ios_unit_test(
    name = "TabletSystemTests",
    minimum_os_version = "26.0",
    runner = ":DisplayTestRunner",
    deps = [
        ":TabletSystemTestsLib",
    ],
)

# The resizable chat-list column (SplitColumnWidth.swift) alone.
swift_library(
    name = "SplitColumnWidthTestsLib",
    testonly = True,
    srcs = [
        "Tests/SplitColumnWidthTests.swift",
        "Tests/SplitMasterWidthTests.swift",
    ],
    deps = [
        ":Display",
    ],
)

ios_unit_test(
    name = "SplitColumnWidthTests",
    minimum_os_version = "26.0",
    runner = ":DisplayTestRunner",
    deps = [
        ":SplitColumnWidthTestsLib",
    ],
)

# Automatic Power Saving following the system's energy signals on every device (EnergyRules.swift) alone.
swift_library(
    name = "EnergyRulesTestsLib",
    testonly = True,
    srcs = [
        "Tests/EnergyRulesTests.swift",
    ],
    deps = [
        ":Display",
        "//submodules/SSignalKit/SwiftSignalKit:SwiftSignalKit",
    ],
)

ios_unit_test(
    name = "EnergyRulesTests",
    minimum_os_version = "26.0",
    runner = ":DisplayTestRunner",
    deps = [
        ":EnergyRulesTestsLib",
    ],
)

# The refresh gate of the shared display link's `.fps(n)` requests (DisplayLinkAnimator.swift) alone.
swift_library(
    name = "DisplayLinkRateGateTestsLib",
    testonly = True,
    srcs = [
        "Tests/DisplayLinkRateGateTests.swift",
    ],
    deps = [
        ":Display",
    ],
)

ios_unit_test(
    name = "DisplayLinkRateGateTests",
    minimum_os_version = "26.0",
    runner = ":DisplayTestRunner",
    deps = [
        ":DisplayLinkRateGateTestsLib",
    ],
)

# The second iPad batch of the iPadOS 27 audit (TabletEnergyRules, TabletMainMenuRules, TabletPencilRules,
# TabletOrientationRules) alone.
swift_library(
    name = "TabletSecondBatchTestsLib",
    testonly = True,
    srcs = [
        "Tests/TabletSecondBatchRulesTests.swift",
        "Tests/TabletReviewFixesTests.swift",
    ],
    deps = [
        ":Display",
        "//submodules/SSignalKit/SwiftSignalKit:SwiftSignalKit",
    ],
)

ios_unit_test(
    name = "TabletSecondBatchTests",
    minimum_os_version = "26.0",
    runner = ":DisplayTestRunner",
    deps = [
        ":TabletSecondBatchTestsLib",
    ],
)

# DisplayAccessibilityTests need a running UIApplication (ListViewImpl's CADisplayLink is nil without one). The host
# links Display and AsyncDisplayKit itself so the test bundle does not carry a second copy: ASDK's `+load` creating a
# UIView while XCTest injects the bundle deadlocks in `+[UIScreen initialize]`.
swift_library(
    name = "DisplayAccessibilityTestHostLib",
    testonly = True,
    srcs = [
        "TestHost/AccessibilityTestHost.swift",
    ],
    deps = [
        ":Display",
        "//submodules/AsyncDisplayKit:AsyncDisplayKit",
        "//submodules/SSignalKit/SwiftSignalKit:SwiftSignalKit",
    ],
)

plist_fragment(
    name = "DisplayAccessibilityTestHostInfoPlist",
    extension = "plist",
    template = """
    <key>CFBundleIdentifier</key>
    <string>org.telegram.DisplayAccessibilityTestHost</string>
    <key>CFBundleName</key>
    <string>DisplayAccessibilityTestHost</string>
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
    name = "DisplayAccessibilityTestHost",
    testonly = True,
    bundle_id = "org.telegram.DisplayAccessibilityTestHost",
    families = ["iphone"],
    minimum_os_version = "26.0",
    infoplists = [":DisplayAccessibilityTestHostInfoPlist"],
    deps = [
        "//Tests/Common:Main",
        ":DisplayAccessibilityTestHostLib",
    ],
)

# The reused test simulator would otherwise keep the previous host build (and with it the previous Display/ASDK).
sh_binary(
    name = "UninstallDisplayAccessibilityTestHost",
    srcs = ["TestHost/uninstall_test_host.sh"],
)

ios_test_runner(
    name = "DisplayAccessibilityTestRunner",
    pre_action = ":UninstallDisplayAccessibilityTestHost",
    device_type = TEST_SIMULATOR_DEVICE,
    os_version = TEST_SIMULATOR_OS,
)

ios_unit_test(
    name = "DisplayAccessibilityTests",
    minimum_os_version = "26.0",
    # One reused simulator ("BAZEL_TEST_<device>_<os>") instead of a fresh one per run.
    env = {"REUSE_GLOBAL_SIMULATOR": "1"},
    runner = ":DisplayAccessibilityTestRunner",
    test_host = ":DisplayAccessibilityTestHost",
    deps = [
        ":DisplayAccessibilityTestsLib",
    ],
    visibility = [
        "//visibility:public",
    ],
)
