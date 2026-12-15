# tgcalls: AV1 build pieces, the call screen's video debug controls

Source: Telegram-iOS release-13.5's `submodules/TgVoipWebrtc/CLAUDE.md`, moved here in the 13.5 sync with Nanogram's differences marked **Nanogram**. Upstream's `Sources/`, `PublicHeaders/` and `tests/` of `submodules/TgVoipWebrtc` are the tgcalls fork's `ios/` directory here (`submodules/TgVoipWebrtc/tgcalls/ios/`).

## AV1: the build pieces

What AV1 in `InstanceV2ReferenceImpl` needs at build time. Its behaviour is in `tgcalls/CLAUDE.md`, "AV1 in
InstanceV2ReferenceImpl".

- **SVT-AV1** is vendored at v4.3.1 (upstream commit `462771f87694e959cc1d3f9addde23d7015662e3`, github.com/AOMediaCodec/SVT-AV1; 4.2.0 was `9292ec8e`) in
  `third-party/svt-av1/SVT-AV1/`. The tree holds the CMake files, `Source/API`, `Source/Lib`, the `fastfeat` and
  `safestringlib` third-party directories it builds, and the licences.
  - The genrule `svt_av1_build` runs `build-svt-av1-bazel.sh` (CMake with Unix Makefiles, webp's pattern) and produces
    `libSvtAv1Enc.a`. `cc_library svt_av1` exports the header as `svt-av1/EbSvtAv1Enc.h`.
  - The tree is upstream's, unmodified (diff against the tag is empty for the vendored directories). An update replaces
    `Source/API`, `Source/Lib`, `third_party/{fastfeat,safestringlib}`, `cmake/toolchains`, `CMakeLists.txt` and the licences
    from the new tag. Check `EbSvtAv1EncConfiguration` for new fields (`svt_av1_enc_init_handle` sets their defaults; the
    struct size does not change, new bytes come out of the padding) and the `OFF` CMake options (`MINIMAL_BUILD`,
    `MOBILE_BUILD` excludes `RTC_BUILD`, `ENABLE_FAST_DECODE_3`): none is passed. `tests/SvtAv1ApiTest.cpp` pins the
    defaults of the opt-in fields (frame skipping, runtime mini-GOP, fast-decode bits).
  - 4.3.x RTC changes that are on without an option, so they need the on-device AV1 call check against 4.2.0 (picture
    quality and CPU): retuned presets, low-delay tile parallelism inside the encoder, screen-content tools in RTC
    (`RTC_INTRABC`, `FTR_RTC_INTER_PALETTE` in `EbDebugMacros.h`, content-gated), faster CBR recovery after key frames and
    64-byte aligned picture rows (4.3.1: 8-11% fewer cycles at presets 7-12).
  - It always builds `CMAKE_BUILD_TYPE=Release` with `RTC_BUILD=ON`, in debug configurations too: an unoptimised
    encoder cannot keep up in real time.
  - The script gives the deployment target to the assembler as well (`ASMFLAGS`). CMake builds the NEON `.S` files as
    its ASM language, which does not read `CFLAGS`; without it they carry the SDK's own minimum OS and the app's link
    warns.
  - `sysctl` is called as `/usr/sbin/sysctl`, which is not on the genrule's PATH. Linux uses the system cmake.
- **dav1d for WebRTC.** WebRTC's `modules/video_coding/codecs/av1/dav1d_decoder.cc`, built in `third-party/webrtc/BUILD`,
  includes `third_party/dav1d/libdav1d/include/dav1d/dav1d.h`. `//third-party/dav1d:dav1d_webrtc` publishes the headers
  at that path (the genrule `dav1d_webrtc_headers`) over the same `dav1d_lib` that FFmpeg links. There is no second
  dav1d.
- **`TGCALLS_ENABLE_AV1`** is defined by the Bazel targets only: the `TgVoipWebrtc` objc_library and `tgcalls_core`.
  They compile `av1_sources` and the Darwin AV1 decoder and depend on `//third-party/svt-av1:svt_av1`.
  - Telegram-Mac's `tgcalls/Package.swift` does not define it, and excludes `tgcalls/av1`,
    `Av1VideoToolboxDecoder.{cpp,h}` and `TGRTCVideoDecoderAV1.{mm,h}`.
  - AV1 code in shared files sits under the define: the Darwin interface and decoder factory, `InstanceV2ReferenceImpl`
    and the fake platform.
  - A new AV1 source file joins both BUILD lists and that `exclude:` list.
- **Group calls** (tgcalls `CLAUDE.md`, "AV1 in group calls"): both group engines build their decoder factory with
  `makeVideoDecoderFactoryWithAv1()` under the define. The in-app screen share sends AV1 on both of its layers
  (Every, the default), on its top layer, or as one AV1 layer; two layers go through tgcalls'
  `CustomSimulcastEncoderAdapter`, which
  `tgcalls_core` lists explicitly (the glob excludes `platform/darwin/**`; the adapter is plain C++) so the CLI runs the
  same adapter and stream hook as iOS.
  `group/GroupVideoPayloadTypes.cpp` and `group/GroupAv1Decision.cpp` are in both source lists and compile without the
  define (Telegram-Mac); `av1/Av1TopLayerFactory.cpp` and `av1/Av1TopStreamEncoder.cpp` are in `av1_sources`.
- **The host tests** compile with `av1_test_copts` / `av1_test_linkopts`. `av1_videotoolbox_decoder_test`, and the
  `av1_videotoolbox_decoder` cc_library it uses, are macOS-only. That test lives in `tgcalls/av1/`, not
  `platform/darwin/`, because the objc_library compiles every source under `platform/darwin` and a test `main()` would
  land in the app. **Nanogram**: the app glob also leaves out `platform/darwin/**/*Test.cpp` (upstream's
  `H265RoundTripTest.cpp` and `iOS/CallPlayoutRecorderTest.cpp` sit there; the first was compiled into the app library).

## The call screen's video debug controls

Debug Settings ▸ "Call video debug controls" (`ExperimentalUISettings.callVideoDebugControls`) puts a panel on the 1:1
call screen (`CallVideoDebugOverlayView`, laid out by `CallControllerNodeV2`): the camera sender's codec and bitrate
overrides and the engine's latest `video stats` line, polled every second. A tap opens action sheets that set the codec
(auto, AV1, H265, H264, VP9, VP8) or the bitrate cap (default 1200, 150–5000 kbps) through
`PresentationCallImpl.setVideoSendOverrides` → `OngoingCallContext.setVideoSendOverrides` (kept and replayed when the
native context is created, as the AV1 power value is) → `Instance::setVideoSendCodecOverride` /
`setVideoSendMaxBitrateKbps`. They act on this phone's camera only, at once and without a renegotiation, and only on
call versions 10.0.0 and 11.0.0; the engine side is in `tgcalls/CLAUDE.md`, "AV1 in InstanceV2ReferenceImpl". The
setting is read when the call screen is created, and works in release builds.
