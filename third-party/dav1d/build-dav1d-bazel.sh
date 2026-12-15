#!/bin/bash

set -e

ARCH="$1"

BUILD_DIR="$2"

MESON_OPTIONS="--buildtype=release --default-library=static -Denable_tools=false -Denable_tests=false"
CROSSFILE=""

if [ "$ARCH" = "arm64" ]; then
    TARGET_CROSSFILE="$BUILD_DIR/dav1d/package/crossfiles/arm64-iPhoneOS-custom.meson"
    custom_xcode_path="$(xcode-select -p)"
    IOS_SYSROOT="$custom_xcode_path/Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS.sdk"
    # The submodule's own crossfile stays at iOS 11; this one carries the app's floor so clang picks apple-a12.
    cat > "$TARGET_CROSSFILE" << MESONEOF
[binaries]
c = ['clang', '-arch', 'arm64', '-isysroot', '$IOS_SYSROOT']
cpp = ['clang++', '-arch', 'arm64', '-isysroot', '$IOS_SYSROOT']
objc = ['clang', '-arch', 'arm64', '-isysroot', '$IOS_SYSROOT']
objcpp = ['clang++', '-arch', 'arm64', '-isysroot', '$IOS_SYSROOT']
ar = 'ar'
strip = 'strip'

[built-in options]
c_args = ['-miphoneos-version-min=26.0']
cpp_args = ['-miphoneos-version-min=26.0']
c_link_args = ['-miphoneos-version-min=26.0']
cpp_link_args = ['-miphoneos-version-min=26.0']
objc_args = ['-miphoneos-version-min=26.0']
objcpp_args = ['-miphoneos-version-min=26.0']

[properties]
root = '$custom_xcode_path/Platforms/iPhoneOS.platform/Developer'
needs_exe_wrapper = true

[host_machine]
system = 'darwin'
subsystem = 'ios'
kernel = 'xnu'
cpu_family = 'aarch64'
cpu = 'aarch64'
endian = 'little'
MESONEOF
    CROSSFILE="../package/crossfiles/arm64-iPhoneOS-custom.meson"
elif [ "$ARCH" = "sim_arm64" ]; then
    rm -f "arm64-iPhoneSimulator-custom.meson"
    TARGET_CROSSFILE="$BUILD_DIR/dav1d/package/crossfiles/arm64-iPhoneSimulator-custom.meson"
    cp "$BUILD_DIR/arm64-iPhoneSimulator.meson" "$TARGET_CROSSFILE"
    custom_xcode_path="$(xcode-select -p)/"
    sed -i '' "s|/Applications/Xcode.app/Contents/Developer/|$custom_xcode_path|g" "$TARGET_CROSSFILE"
    CROSSFILE="../package/crossfiles/arm64-iPhoneSimulator-custom.meson"
elif [ "$ARCH" = "macos_arm64" ]; then
    TARGET_CROSSFILE="$BUILD_DIR/dav1d/package/crossfiles/arm64-MacOSX-custom.meson"
    custom_xcode_path="$(xcode-select -p)"
    MACOS_SYSROOT="$custom_xcode_path/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk"
    cat > "$TARGET_CROSSFILE" << MESONEOF
[binaries]
c = ['clang', '-arch', 'arm64', '-isysroot', '$MACOS_SYSROOT']
cpp = ['clang++', '-arch', 'arm64', '-isysroot', '$MACOS_SYSROOT']
objc = ['clang', '-arch', 'arm64', '-isysroot', '$MACOS_SYSROOT']
objcpp = ['clang++', '-arch', 'arm64', '-isysroot', '$MACOS_SYSROOT']
ar = 'ar'
strip = 'strip'

[built-in options]
c_args = ['-mmacosx-version-min=14.0']
cpp_args = ['-mmacosx-version-min=14.0']
c_link_args = ['-mmacosx-version-min=14.0']
cpp_link_args = ['-mmacosx-version-min=14.0']
objc_args = ['-mmacosx-version-min=14.0']
objcpp_args = ['-mmacosx-version-min=14.0']

[properties]
root = '$custom_xcode_path/Platforms/MacOSX.platform/Developer'
needs_exe_wrapper = false

[host_machine]
system = 'darwin'
subsystem = 'macos'
kernel = 'xnu'
cpu_family = 'aarch64'
cpu = 'arm64'
endian = 'little'
MESONEOF
    CROSSFILE="../package/crossfiles/arm64-MacOSX-custom.meson"
elif [ "$ARCH" = "linux_arm64" ] || [ "$ARCH" = "linux_x86_64" ]; then
    # Native Linux build - no cross file needed
    CROSSFILE=""
else
    echo "Unsupported architecture $ARCH"
    exit 1
fi

pushd "$BUILD_DIR/dav1d"
rm -rf build
mkdir build
pushd build

# Meson 1.12 needs Python >= 3.10: the genrule passes the pinned interpreter (@meson_python) and meson.py (@meson).
# No fallback to a `meson` or `python3` on PATH (the system Python 3.9 would make Meson exit, or worse, pass).
: "${MESON_PYTHON:?MESON_PYTHON (pinned CPython >= 3.10) is not set: dav1d is built by the //third-party/dav1d genrule}"
: "${MESON_PY:?MESON_PY (pinned meson.py) is not set: dav1d is built by the //third-party/dav1d genrule}"
MESON_CMD=("$MESON_PYTHON" -I "$MESON_PY")

if [ -n "$CROSSFILE" ]; then
    "${MESON_CMD[@]}" setup .. --cross-file="$CROSSFILE" $MESON_OPTIONS
else
    "${MESON_CMD[@]}" setup .. $MESON_OPTIONS
fi
ninja

popd
popd

