"""The simulator every ios_test_runner in this repo runs on.

Upstream pins each runner to a device/OS pair of its own CI machines (e.g. iOS 26.5),
and xctestrunner refuses an OS version that is not installed, so `tg test` failed for
every app-side test here. Keep these in sync with an installed runtime:

    xcrun simctl list runtimes -j   # each runtime lists its supported device types

After an Xcode update that brings a new simulator runtime, change these two values.
"""

TEST_SIMULATOR_DEVICE = "iPhone 17"
TEST_SIMULATOR_OS = "27.3"

# The widget harness runs on the previous runtime: on the iOS 27.3 simulator runtime (24C64, macOS 26C62 host) every
# ExtensionKit libXPCService extension start traps inside Apple's ExtensionFoundation ("EXRunningLibXPCServiceExtension
# .swift:57: Fatal error: Unable to set local state flag"), before any of our code runs, so the WidgetRuntime extension
# never boots there; the same tests pass on 27.2 (2026-12-16). Move it back to TEST_SIMULATOR_OS once a runtime update
# fixes the crash.
WIDGET_HARNESS_SIMULATOR_OS = "27.2"
