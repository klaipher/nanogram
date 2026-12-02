"""Abseil compiled with the same NDEBUG as the WebRTC and tgcalls that include it.

WebRTC and tgcalls define NDEBUG in every build except an iOS dbg one (`optimization_flags` on `:debug_build` in
third-party/webrtc/BUILD and submodules/TgVoipWebrtc/BUILD; the host tests, the tgcalls CLI and Tests/BroadcastRunner
put -DNDEBUG in their own copts). The abseil module is compiled with the toolchain's flags only, which have NDEBUG under
-c opt and nowhere else. Abseil's swiss tables differ with NDEBUG: `ReentranceGuard` (raw_hash_set.h) is an empty inline
class with it and, without it, holds a reference and the capacity and has an out-of-line constructor in
raw_hash_set.cc. A host binary built with -c dbg (as `Make.py test` builds) linked the strong constructor from abseil
into WebRTC's NDEBUG `raw_hash_set::construct`, which runs it on a 1-byte guard: every `flat_hash_set` insert wrote 16
bytes over the stack (//Tests/BroadcastRunner:harness_test died in WebRtcVoiceEngine::RegisterSendChannel with
__stack_chk_fail; the other host tests only survived by stack layout).

`abseil_with_webrtc_ndebug` compiles its deps (the abseil targets) with -DNDEBUG added where `ndebug` is True (the
caller passes WebRTC's own select on `:debug_build`, so the two cannot drift) and the toolchain does not add it already
(anything but -c opt). Everywhere else the transition returns the settings unchanged, so those builds keep their
configuration and their cached abseil: the iOS app in dbg (neither has NDEBUG) and every opt build (both have it).

The decision is the select, not the platform read inside the transition: a first version looked at `cpu` and
`platforms` and still gave the iOS-simulator test bundles an NDEBUG abseil (their WebRTC, without NDEBUG, then missed
the out-of-line `ReentranceGuard` at link). A blanket `--per_file_copt=external/abseil-cpp\\+/.*@-DNDEBUG` cannot do
this either: it also reaches the iOS dbg app.
"""

load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")
load("@rules_cc//cc/common:cc_common.bzl", "cc_common")

_COPT = "//command_line_option:copt"
_COMPILATION_MODE = "//command_line_option:compilation_mode"

def _abseil_ndebug_transition_impl(settings, attr):
    copts = settings[_COPT]
    if not attr.ndebug or settings[_COMPILATION_MODE] == "opt" or "-DNDEBUG" in copts:
        return {_COPT: copts}
    return {_COPT: copts + ["-DNDEBUG"]}

_abseil_ndebug_transition = transition(
    implementation = _abseil_ndebug_transition_impl,
    inputs = [_COPT, _COMPILATION_MODE],
    outputs = [_COPT],
)

def _abseil_with_webrtc_ndebug_impl(ctx):
    return [cc_common.merge_cc_infos(cc_infos = [dep[CcInfo] for dep in ctx.attr.deps])]

abseil_with_webrtc_ndebug = rule(
    implementation = _abseil_with_webrtc_ndebug_impl,
    doc = "Forwards the CcInfo of `deps` (abseil targets), built with WebRTC's NDEBUG. See the file comment.",
    attrs = {
        "deps": attr.label_list(
            cfg = _abseil_ndebug_transition,
            providers = [CcInfo],
        ),
        "ndebug": attr.bool(
            mandatory = True,
            doc = "Whether WebRTC has NDEBUG in this configuration: pass select({':debug_build': False, " +
                  "'//conditions:default': True}), as `optimization_flags` does.",
        ),
    },
    provides = [CcInfo],
)
