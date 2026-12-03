
load("@rules_cc//cc:cc_library.bzl", "cc_library")
load("@rules_cc//cc:cc_test.bzl", "cc_test")

headers = [
    "opus.h",
    "opus_defines.h",
    "opus_multistream.h",
    "opus_projection.h",
    "opus_types.h",
]

libs = [
    "opus",
]

# libopus v1.6.1 (fork klaipher/opus branch nanogram, 80d0c3d10b0980a2ab151a75ee425ab8373d52fc: official tag v1.6.1
# 22244de5 plus upstream f1afc422 "Fix celt_sin()" and 228a0f85 "bbwenet bugfix", both only for the bandwidth extension)
# from the submodule in opus/, the same commit Android pins (shared/shared-libraries.json "opus"). Built with the shared options
# (shared/opus/opus-options.sh): deep PLC (calls raise the decoder complexity to 5 for lost-packet concealment, tgcalls
# AudioLossPolicy.h) and OSCE speech enhancement (LACE + NoLACE + bandwidth extension, opt-in voice-message playback)
# compiled in; complexity 0 decoders are unchanged.
filegroup(
    name = "opus_sources",
    srcs = glob(
        ["opus/**/*"],
        # dotfiles (opus/.git holds a per-worktree gitdir path) would change the action digest per worktree
        exclude = [
            "opus/**/.*",
        ],
    ),
)

genrule(
    name = "opus_build",
    srcs = [
        "build-opus-bazel.sh",
        # The option list and the model fetch script live in nanogram-deps (the `shared/` submodule), one source for iOS
        # and Mac. The model archive is pinned in MODULE.bazel (opus_models_tar_gz) like libjpeg-turbo's.
        "//shared/opus:opus-options.sh",
        "//shared/opus:fetch-models.sh",
        "@opus_models_tar_gz//file",
        ":opus_sources",
    ],
    cmd_bash =
    """
    set -ex

    if [ "$(TARGET_CPU)" == "ios_armv7" ]; then
        BUILD_ARCH="armv7"
    elif [ "$(TARGET_CPU)" == "ios_arm64" ]; then
        BUILD_ARCH="arm64"
    elif [ "$(TARGET_CPU)" == "ios_sim_arm64" ]; then
        BUILD_ARCH="sim_arm64"
    elif [ "$(TARGET_CPU)" == "ios_x86_64" ]; then
        BUILD_ARCH="x86_64"
    elif [ "$(TARGET_CPU)" == "k8" ] || [ "$(TARGET_CPU)" == "x86_64" ]; then
        BUILD_ARCH="linux_x86_64"
    elif [ "$(TARGET_CPU)" == "aarch64" ] || [ "$(TARGET_CPU)" == "arm64" ]; then
        BUILD_ARCH="linux_arm64"
    elif [ "$(TARGET_CPU)" == "darwin_arm64" ]; then
        BUILD_ARCH="macos_arm64"
    else
        echo "Unsupported architecture $(TARGET_CPU)"
        exit 1
    fi

    BUILD_DIR="$(RULEDIR)/build_$${BUILD_ARCH}"
    rm -rf "$$BUILD_DIR"
    mkdir -p "$$BUILD_DIR"

    if [ "$${BUILD_ARCH}" = "linux_x86_64" ] || [ "$${BUILD_ARCH}" = "linux_arm64" ]; then
        EXTRA_PATH=""
    else
        CMAKE_BIN_DIR="$$(pwd)/$$(dirname $(execpath @cmake//:cmake))"
        NINJA_BIN_DIR="$$(pwd)/$$(dirname $(execpath @ninja//:ninja))"
        EXTRA_PATH="$$CMAKE_BIN_DIR:$$NINJA_BIN_DIR"
    fi

    cp $(location :build-opus-bazel.sh) "$$BUILD_DIR/"
    cp $(location //shared/opus:opus-options.sh) "$$BUILD_DIR/"
    cp $(location //shared/opus:fetch-models.sh) "$$BUILD_DIR/"

    SOURCE_PATH="third-party/opus/opus"

    cp -R "$$SOURCE_PATH" "$$BUILD_DIR/"

    # Deep PLC and the OSCE speech enhancer compile the model weights into libopus: verify the pinned
    # archive, check it matches the opus pin (autogen.sh) and extract only the needed files into this build COPY, never
    # into the submodule. The Watch app does not use this target.
    rm -rf "$$BUILD_DIR/opus/.git"
    sh "$$BUILD_DIR/fetch-models.sh" --archive "$(location @opus_models_tar_gz//file)" "$$BUILD_DIR/opus"

    mkdir -p "$$BUILD_DIR/Public/opus"

    if [ -n "$$EXTRA_PATH" ]; then
        PATH="$$EXTRA_PATH:$$PATH" sh $$BUILD_DIR/build-opus-bazel.sh $$BUILD_ARCH "$$BUILD_DIR/opus" "$$BUILD_DIR"
    else
        sh $$BUILD_DIR/build-opus-bazel.sh $$BUILD_ARCH "$$BUILD_DIR/opus" "$$BUILD_DIR"
    fi
    """ +
    "\n".join([
        "cp -f \"$$BUILD_DIR/opus/include/{}\" \"$(location Public/opus/{})\"".format(header, header) for header in headers
    ]) +
    "\n" +
    "\n".join([
        "cp -f \"$$BUILD_DIR/build/lib{}.a\" \"$(location Public/opus/lib/lib{}.a)\"".format(lib, lib) for lib in libs
    ]) +
    "\n" + "rm -rf \"$$BUILD_DIR\"",
    outs = ["Public/opus/" + x for x in headers] +
    ["Public/opus/lib/lib{}.a".format(x) for x in libs],
    tools = [
        "@cmake//:all",
        "@cmake//:cmake",
        "@ninja//:ninja",
    ],
    visibility = [
        "//visibility:public",
    ]
)

cc_library(
    name = "opus_lib",
    srcs = [":Public/opus/lib/lib" + x + ".a" for x in libs],
)

cc_library(
    name = "opus",
    hdrs = [":Public/opus/" + x for x in headers],
    includes = [
        "Public",
    ],
    deps = [
        ":opus_lib",
    ],
    visibility = [
        "//visibility:public",
    ],
)

# The same headers with Public/opus on the include path, for sources that include <opus_multistream.h> without the
# opus/ prefix (xiph/opusfile).
cc_library(
    name = "opus_flat_headers",
    hdrs = [":Public/opus/" + x for x in headers],
    includes = [
        "Public/opus",
    ],
    deps = [
        ":opus_lib",
    ],
    visibility = [
        "//visibility:public",
    ],
)

# The DNN weights blob of libopus 1.6.1 (upstream Telegram-iOS 13.5): libopus's own dnn/write_lpcnet_weights.c writes it
# from the release's weight tables (1,998,208 bytes: DRED, PLC, FARGAN, PitchDNN). The server lists the same blob in
# messages.getVoipModels; the app downloads it (TelegramCallsUI OpusDredWeightsLoader pins its size and sha256) and
# tgcalls takes it as GroupInstanceDescriptor::opusDnnWeights / Descriptor::opusDnnWeights (none: no DRED).
# Nanogram difference: our libopus is NOT built with upstream's USE_WEIGHTS_FILE and --enable-dred. It comes from the
# opus submodule pin with the shared options (shared/opus/opus-options.sh: OPUS_DRED=OFF, deep PLC and OSCE weights
# compiled in), so deep PLC and voice-message enhancement work without a download, and DRED stays off until the shared
# options turn it on for all three apps. The blob is still made here for the host tests that read it
# (//third-party/webrtc DRED tests, TgVoipWebrtc group_opus_dred_test).
# It is written from the 1.6.1 RELEASE tarball, not from our pin plus the model archive (opus_models_tar_gz): the
# archive's dnn/*_data.c tables are a different export (the blob from them is 8,785,408 bytes), so only the release
# tables give the server's blob (sha256 f4aed08a74ad36089194989e17514f0d9cd17ecde4d5c866470ea764387a84c8, checked
# 2026-12-01). The tarball (@opus_release_tar_gz, pinned in MODULE.bazel; sha256
# 6ffcb593207be92584df15b32466ed64bbec99109f007c82205f0194572411a1) is test input only; libopus never builds from it,
# and nothing in the app depends on this target.
genrule(
    name = "opus_dnn_weights",
    srcs = ["@opus_release_tar_gz//file"],
    outs = ["opus_dnn_weights.bin"],
    cmd_bash = """
    set -e
    WORK="$$(mktemp -d)"
    tar -xzf $(location @opus_release_tar_gz//file) -C "$$WORK"
    SRC="$$WORK/opus-1.6.1"
    cc -O1 -w -DENABLE_DRED -I"$$SRC/include" -I"$$SRC/celt" -I"$$SRC/silk" -I"$$SRC/dnn" \
        "$$SRC/dnn/write_lpcnet_weights.c" "$$SRC/dnn/parse_lpcnet_weights.c" -lm -o "$$WORK/write_weights"
    (cd "$$WORK" && ./write_weights)
    cp "$$WORK/weights_blob.bin" "$@"
    rm -rf "$$WORK"
    """,
    visibility = ["//visibility:public"],
)

# Upstream's host check that libopus carries DRED and takes its weights from the blob. Manual here: our libopus is built
# with OPUS_DRED=OFF (shared/opus/opus-options.sh), so its DRED checks fail by design. Drop the tag when the shared
# options turn DRED on.
# ./build-input/bazel-9.2.0-darwin-arm64 test //third-party/opus:opus_dred_smoke_test
cc_test(
    name = "opus_dred_smoke_test",
    srcs = ["tests/OpusDredSmokeTest.c"],
    args = ["$(rootpath :opus_dnn_weights)"],
    data = [":opus_dnn_weights"],
    tags = ["manual"],
    deps = [":opus"],
)
