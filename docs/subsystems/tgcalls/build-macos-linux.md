# tgcalls: macOS and Linux builds, the WebRTC fork

Source: Telegram-iOS release-13.5's `submodules/TgVoipWebrtc/CLAUDE.md`, moved here in the 13.5 sync with Nanogram's differences marked **Nanogram**. Upstream's `Sources/`, `PublicHeaders/` and `tests/` of `submodules/TgVoipWebrtc` are the tgcalls fork's `ios/` directory here (`submodules/TgVoipWebrtc/tgcalls/ios/`).

## macOS Build Support

This repo has been patched to support native macOS arm64 builds (`darwin_arm64` CPU) in addition to the original iOS targets. Changes made:
- `third-party/webrtc/BUILD` — added `@platforms//os:linux` to `arch_specific_cflags` select (fixes macOS getting Linux flags via `//conditions:default`); moved `cocoa_threading.mm` from `cc_library` to `webrtc_platform_helpers` `objc_library` (Bazel 8 rejects `.mm` in `cc_library`); replaced UIKit with AppKit for macOS
- `third-party/openh264/BUILD` — added `//conditions:default` to `select()` statements
- **Nanogram**: abseil is the module `abseil-cpp` (the klaipher/webrtc fork's `third_party/abseil-cpp` checkout, now the fork klaipher/abseil-cpp `nanogram` at e1105dd0 = abseil d9b93ccc plus `ABSL_OPTION_HARDENED 1` and `ABSL_OPTION_USE_STD_SOURCE_LOCATION 0`, options.h equal to Telegram-iOS 13.5's, through `MODULE.bazel`'s `local_path_override`), not upstream's vendored `third-party/webrtc/absl` tree; consumers add `-Iexternal/abseil-cpp+`. If Apple Clang rejects lifetimebound, use the fork's `nanogram/apply_abseil_workaround.sh` (patched copy, never edit the submodule)
- **Host builds define `NDEBUG` in every compilation mode** (`debug_build` in `third-party/webrtc/BUILD` and here
  matches the iOS debug app only): the host tests, the tgcalls CLI and `Tests/BroadcastRunner` set `-DNDEBUG` in their
  own copts, and a binary whose parts disagree on `RTC_DCHECK_IS_ON` sees two layouts of one class (a stack smash, or an
  unresolved `UnreachableCodeReached`, under the `-c dbg` that `Make.py test` forces). absl follows the same select:
  its swiss tables change layout with `NDEBUG`, and a mismatch corrupts every `flat_hash_set`.
  **Nanogram**: our abseil is the module, built with its own copts, so on its own it does NOT follow that select: the
  toolchain gives it `NDEBUG` only under `-c opt`. `:absl` in `third-party/webrtc/BUILD` therefore reaches the module
  through `abseil_with_webrtc_ndebug` (`third-party/webrtc/abseil_ndebug.bzl`), a transition that adds `-DNDEBUG` to
  abseil's copts where `optimization_flags` has it and the toolchain does not: the rule's `ndebug` attribute is the same
  select on `:debug_build`, so the two cannot drift. Host dbg and fastbuild (and iOS fastbuild) get an `NDEBUG` abseil;
  the iOS dbg app and every opt build keep their configuration and their cached abseil. Before it (2026-12-02, abseil
  d9b93ccc) a host `-c dbg` binary linked abseil's out-of-line `ReentranceGuard` constructor into WebRTC's `NDEBUG`
  swiss tables, which run it on a 1-byte guard: `//Tests/BroadcastRunner:harness_test` died in `__stack_chk_fail` under
  `WebRtcVoiceEngine::RegisterSendChannel`, and the other host tests only survived by stack layout. A first version of
  the transition read `cpu` and `platforms` to decide and gave the iOS-simulator test bundles an `NDEBUG` abseil (their
  WebRTC then missed the out-of-line constructor at link); the select is the fix. A blanket
  `--per_file_copt=external/abseil-cpp\+/.*@-DNDEBUG` is wrong: it also reaches the iOS dbg app. Never depend on
  `@abseil-cpp//...` directly: a second path links a second abseil without the transition. Check with
  `bazel cquery -c dbg 'deps(<test>) intersect @abseil-cpp//absl/container:raw_hash_set' --output=starlark
  --starlark:expr='build_options(target)["//command_line_option:copt"]'` (host: `-DNDEBUG` last; iOS dbg: absent).
- **The macOS host builds WebRTC without `WEBRTC_IOS`** (`macos_specific_flags`, the `@platforms//os:macos` branch of
  `arch_specific_cflags` in `third-party/webrtc/BUILD`), as tgcalls' host targets are built (`WEBRTC_MAC`; in tgcalls
  `WEBRTC_IOS` means the iOS app: its audio device and its options). The define changes the layout of WebRTC API types
  (`AudioOptions` has `ios_force_software_aec_HACK` under it, `AudioDeviceModule` two more virtuals), so a library and
  a caller built on different sides of it read every option one field off; `channel_manager_test`'s
  `TestAudioOptionsHaveTheLibrarysLayout` fails then. The iOS app (both defined) and Linux (neither) agree too. Without
  `WEBRTC_IOS` the host voice engine turns on software echo cancellation, AGC and noise suppression, and Opus encodes
  at complexity 9 (5 on iOS): the CLI's fake audio device reports the three built in (`cliAudioDeviceOptions()`), as
  the app's shared call device does, or noise suppression removes its test tones.
- **WebRTC's DCHECKs on the host**: build the CLI with `--copt=-DDCHECK_ALWAYS_ON --platform_suffix=dcheck` (every
  file then agrees on `RTC_DCHECK_IS_ON`; the suffix keeps the normal outputs cached) and run the p2p versions, the
  group runs, `--mode group-churn` and the suites with it. It is the check for thread and lifecycle contracts that
  release builds and the host tests never assert (its send frame rates are lower: `run-av1-tests.sh`'s fps floors fail
  there).

### The WebRTC fork

Upstream's `third-party/webrtc/webrtc` is branch `telegram-m159` (ali-fareed/webrtc): `google/branch-heads/8154` (M159)
plus nine commits, each marked `TGCALLS SEAM` or `TGCALLS PATCH` in the source. `git log --oneline
google/branch-heads/8154..telegram-m159` lists them; when bumping WebRTC, carry each forward and drop one the moment
upstream grows an equivalent.

**Nanogram**: ours is klaipher/webrtc (branch `nanogram`, the 13.5 sync on `sync-13.5`, 645ecea72), shared by iOS, Mac
and Android: Telegram's `telegram-m159` f52456fd65 (the nine commits below) merged with our own patches, which the
fork's `NANOGRAM-CHANGES.md` lists. The one calls depend on: `audio_decoder_opus.cc` reads the decoder complexity from
`WebRTC-Audio-OpusGeneratePlc/Enabled,complexity:N/` (`NANOGRAM PATCH`; through the decoder's `FieldTrialsView`, never
below DRED's 5), which turns on libopus's deep PLC for the concealment NetEq asks for (tgcalls `AudioLossPolicy.h`).
Others: the macOS audio device (device UID, no key-state polling, no pan-right mixdown, an empty capture buffer
ignored), the OpenH264 trace callback, Android's legacy ADM wiring, the Metal renderer on the main GPU, and
`VideoDecoderFactory::ShouldParseReceiveQp()` (default true, so the receive-side VP8 QP parse is unchanged unless a
factory turns it off). Its abseil, libsrtp (v2.8.3), crc32c and sframe are nested submodules at official commits.

| Commit | Where | Why |
|---|---|---|
| reflector candidates (`.reflector` hostnames) | `p2p/` | Telegram's reflectors as ICE candidates |
| reflector candidates on ports below 1024 | `p2p/` | reflectors listen on 598 |
| `RtpTransport::ProcessRtpPacket` hook | `pc/rtp_transport.{h,cc}` | `GroupNetworkManager` (custom group engine): every received RTP packet; its `isUnresolved` is always true, and tgcalls ignores it |
| the frame decryptor whenever one is set | `video/rtp_video_stream_receiver2.cc` | e2e group calls (8154 still requires `require_frame_encryption`) |
| H.265 without aggregation packets | `modules/rtp_rtcp/source/rtp_packetizer_h265.cc` | our M123 builds (Intel's H.265 RTP code) drop an AP and with it every keyframe's VPS/SPS/PPS; drop the patch once no such build calls (`h265_round_trip_test` pins it, and runs H.265 from VideoToolbox through WebRTC's RTP path and `H26xPacketBuffer` back to VideoToolbox) |
| SEAMS `Options::external_transport_security`, `PeerConnectionObserver::OnUnDemuxableRtpPacket` | `api/peer_connection_interface.h`, `pc/peer_connection.cc` | mtproto on the PeerConnection engines (`InstanceV2ReferenceImpl`, `CallCoreHost`); `GroupInstanceReferenceImpl`'s late-speaker SSRC discovery |
| SEAM: rollback releases an unnegotiated `sctp_mid` | `pc/peer_connection.{h,cc}`, `pc/peer_connection_internal.h`, `pc/sdp_offer_answer.cc` | every PeerConnection engine, no opt-in (below) |
| SEAM `RTCConfiguration::disable_payload_type_demuxing` | `api/peer_connection_interface.{h,cc}`, `pc/sdp_offer_answer.cc` | `GroupInstanceReferenceImpl`: it signals every SSRC and discovers new ones from the dropped packets, so stock payload-type routing to the only receiving audio m-line must not create unsignaled streams |
| Opus DRED (`TGCALLS PATCH: Opus DRED`) | `api/audio_codecs/audio_decoder.{h,cc}`, `api/audio_codecs/opus/{audio_encoder_opus_config,audio_decoder_opus_config}.h`, `api/audio_codecs/opus/audio_{encoder_opus_config,decoder_opus}.cc`, `modules/audio_coding/codecs/opus/`, `modules/audio_coding/neteq/{neteq_impl,packet_buffer}.{h,cc}` | group calls' DRED (telegram-ios `docs/superpowers/specs/2026-11-26-opus-dred-group-calls-design.md`): the encoder's `dred_duration_10ms` and `fixed_packet_loss_percent` (a loss figure RTCP cannot move); libopus is built without its neural weights, so both configs carry `dnn_weights` (the blob `//third-party/opus:opus_dnn_weights`, kept by each instance since libopus reads it in place): no weights, or a blob `WebRtcOpus_DnnWeightsAreWellFormed` refuses (libopus crashes on one that does not parse), means no DRED; behind the field trial `WebRTC-Audio-OpusDred` the decoder runs at complexity 5 and `ParsePayloadWithGap` adds 10 ms frames rebuilt from a packet's DRED over the gap NetEq measured from missing sequence numbers (played late), at priority `AudioDecoder::kDredPriority` (2), kept out of NetEq's arrival statistics and of its FEC counters (`secondary_*`, the packet buffer's discards). The gap is measured only after a newer sequence number: a sequence restart (older number, newer timestamp) is followed without a rebuild, nothing is rebuilt when the packet arrives over 1 s later after the newest one than their timestamps are apart (a stale tail after a stall; a mute shows in the timestamps, so a loss right after an unmute is rebuilt), and the rebuilt 10 ms frames take at most half of the packet buffer's free room, so DRED causes no flush. Opus concealment (`WebRTC-Audio-OpusGeneratePlc`) stops after 1 s of a gap. The trial is not in `experiments/field_trials.py` (its generator wants an upstream bug). Tests: `opus_dred_encoder_test`, `opus_dred_decoder_test`, `neteq_dred_test` (`third-party/webrtc/tests/`); tgcalls' side is `group/GroupOpusDred.h`, built with `TGCALLS_ENABLE_OPUS_DRED` (a tgcalls built without it, against another WebRTC, sends and receives no DRED), with the weights from `GroupInstanceDescriptor::opusDnnWeights` (none: no DRED), or, **Nanogram**, built into libopus (below). 1:1 calls (`InstanceV2ReferenceImpl`) use the same patch without a fixed loss figure (libopus's adaptive mode) and `Descriptor::opusDnnWeights`: "Field trials: the process-wide string, and who reads it" below |

**Nanogram: DRED is on, with the weights built in (2026-12-05).** Our libopus comes from the opus submodule with the shared options (`shared/opus/opus-options.sh`: `OPUS_DRED=ON` beside OSCE and deep PLC, every model's weights compiled in, no `USE_WEIGHTS_FILE`); the tables write Telegram's blob byte for byte (`shared/opus/dnn-blob.py`, `OPUS_DNN_BLOB_SHA256`), so our DRED and Telegram's decode each other. Such a libopus refuses `OPUS_SET_DNN_BLOB`, so the fork adds a `NANOGRAM PATCH` in `modules/audio_coding/codecs/opus/`: `WebRtcOpus_DnnWeightsBuiltIn()` (`opus_interface.{h,cc}`, probed once per process: a DRED decoder parses a TOC-only packet) and, when it answers 1, the encoder (`audio_encoder_opus.cc`) and `WebRtcOpus_DecoderEnableDred` (`audio_decoder_opus.cc`) use the built-in weights and ignore any blob. tgcalls counts built-in weights as usable (`groupOpusDnnWeightsBuiltIn`), `TGCALLS_OPUS_DRED` is True in `submodules/TgVoipWebrtc/BUILD`, and the app neither downloads nor waits (`NanogramOpusDred.weightsBuiltIn`); when DRED is used is upstream's (`GroupCallDredSettings`, `audio_dred`). The Mac builds tgcalls with `TGCALLS_ENABLE_OPUS_DRED` too (Package.swift, `macos/shims` for the Chromium opus include path); Android's CMake defines it as well. The DRED host tests (`opus_dred_*_test`, `neteq_dred_test`, `//third-party/opus:opus_dred_smoke_test`) run with the suite; `//third-party/opus:opus_dnn_weights` (written from the 1.6.1 release tarball, `@opus_release_tar_gz` in `MODULE.bazel`) is test input only.

Upstream already has what the M123 fork patched for: H.265 (packetizer, depacketizer, bitstream parser; tgcalls keeps
its own VideoToolbox H.265 coders, which have no upstream ObjC counterpart), `PeerConnectionDependencies::
dtls_transport_factory` (`tgcalls::MtProtoDtlsTransportFactory` uses it), setParameters matching a pinned codec ignoring
the H.264/H.265 level (`IsSameRtpCodecIgnoringLevel`), and simulcast streams of different codecs (group AV1's Top mode,
`WebRTC-MixedCodecSimulcast`).

The rollback seam closes a wedge that stock WebRTC cannot leave:
when the description that first set up the data-channel transport is rolled
back by a colliding remote offer, `sctp_mid` keeps naming an m-section no
stable description has (and which the remote offer may reuse for media).
`CheckIfNegotiationIsNeeded` then returns true forever for the missing data
section while `GetOptionsForUnifiedPlanOffer` never adds one because the mid is
set — an offer/answer loop for the rest of the call, one round per signaling
RTT, stopping the video send stream twice and flapping the audio channel each
round. The seam releases the mid (signaling- and network-side, without closing
the channels, so `HasDataChannels()` stays true) and the next offer renegotiates
data under a fresh mid. The engine-side cause is fixed too (see `tgcalls/v2wasm/CLAUDE.md`); this seam is the backstop
for any future start glare. Verify with the CLI: `tgcalls_cli --mode p2p --version 19.0.0 --version2 19.0.0 --video`
must show 4 description sets per call and one `Creating data channel`.

mtproto on the PeerConnection engines needs no behaviour patch: it rides the `dtls_transport_factory` slot and
`external_transport_security` (engine-side detail in `tgcalls/CLAUDE.md`, "mtproto transport on the PeerConnection
engines"). Do not reintroduce "Allow SCTP without DTLS"-style patches for it.

**Living on WebRTC's internals (the custom engines).** M159 replaced sigslot with callback lists keyed by the
listener's address, and nothing removes a listener when it is destroyed. Whoever destroys an object that subscribed to
a transport that outlives it must unsubscribe it first: WebRTC's `DcSctpTransport` never does
(`SctpDataChannelProviderInterfaceImpl`'s destructor removes its four registrations, under `DcSctpTransport`'s tag, and
clears its data channel sink first). Two host tests pin it without a fork patch: `sctp_data_channel_provider_test`
poisons the memory freed by the provider's destruction and fires all four signals, so a leftover registration fails it
at once, and `dcsctp_registrations_test` fails when `dcsctp_transport.cc`'s registrations on its transport and the
provider's removals differ (after a WebRTC bump: add the removal). A packet transport's close callback is a single slot that it clears
after running it, so nothing may install one from inside it (the group engine restarts its data channel from a task).
A signed STUN message takes no more attributes: since M159 `StunMessage::AddAttribute` `RTC_CHECK`s it (release
builds abort), and `TurnPort` signs every authenticated request (allocate after the server's challenge, refresh,
permission, channel bind) before it calls the `TurnCustomizer`. tgcalls' `TurnCustomizerImpl` (the custom 1:1 engine's
STUN marking, on with the server's `voip_enable_stun_marking`) takes the signature off, adds `SOFTWARE` and signs again
with the same key (`turn_customizer_test`). The CLI never runs TURN with credentials, so no CLI suite shows this.
`WebRtcVoiceEngine` no longer stops the audio device when destroyed: `ChannelManager` calls `Terminate()` first.
A voice channel no longer applies its `AudioOptions` to the engine's audio processing (M123's did when created and when
it started sending; M159's never does, only `Init` and `ApplyGlobalOptions`), so `ChannelManager::CreateVoiceChannel`
applies them through `ApplyGlobalOptions`, as M123 did (`channel_manager_test`). In the app that rarely shows: the shared
call audio device (`WrappedAudioDeviceModuleIOS`) reports echo cancellation, AGC and noise suppression built in, so the
custom engines' requests go to it, and `WebRTC-Audio-MinimizeResamplingOnMobile` keeps the high-pass filter off; a custom
engine on a plain `AudioDeviceModuleIOS` (`ios_killswitch_disable_call_device`) gets its software noise suppression back.
A custom-engine screen share has no audio processing module at all.

**Re-syncing `third-party/webrtc/BUILD`** at the next bump: its C++ source lists mirror the fork's tree (diff the file
lists between the old and the new fork branch, the fork's own files included, and apply the additions and removals);
the ObjC list (`objc/…`) holds only the classes tgcalls uses and what they need — a link error naming an
`_OBJC_CLASS_$_RTC…` symbol means one more. WebRTC builds as C++20; `WEBRTC_WITHOUT_RUST` keeps corruption detection off
Rust; `third-party/webrtc/sframe` vendors cisco/sframe, which `pc/` uses unconditionally (**Nanogram**: `:sframe` builds
the fork's `webrtc/third_party/sframe` submodule, cisco/sframe 6a37f061, and `:absl`, `:libsrtp`, `:crc32c` likewise
come from the fork's `webrtc/third_party/` trees).

- 8 third-party BUILD files + 8 build shell scripts — added `darwin_arm64 -> macos_arm64` architecture support (opus, libvpx, ffmpeg, dav1d, mozjpeg, webp, libjxl, td)

## Linux Build Support

The repo supports native Linux arm64 builds (x86_64 lacks a wasi-sdk pin in `MODULE.bazel`, which the CLI's embedded wasm
core needs). Key changes from the iOS/macOS-only baseline:
- `.bazelrc` — Apple toolchain settings under `build:macos`, Linux uses default CC toolchain via `build:linux` (auto-selected by `--enable_platform_specific_config`)
- `build-system/BUILD` — `linux_arm64` and `linux_x86_64` config_settings
- `objc_library` → `cc_library` conversions for pure C/C++ targets (ogg, opusfile, rnnoise, opus, libvpx, dav1d, ffmpeg wrappers, WebRTC main target)
- WebRTC BUILD — platform flags via `select()` (`-DWEBRTC_LINUX` vs `-DWEBRTC_MAC`), stdlib task queue instead of GCD on Linux, macOS-only sources excluded
- Third-party genrule build scripts — Linux architecture cases added (libvpx, dav1d, ffmpeg), system cmake/meson/ninja used instead of downloaded macOS binaries
- BoringSSL — `_Generic` C11 guarded for C++ mode (GCC compatibility)
- tgcalls headers — `#include <cstdint>` added for GCC 15 strictness
- **Host `cc_test`s on Linux need `--dynamic_mode=off`**: by default Bazel links tests against `libwebrtc.so`, which
  must resolve every reference of every WebRTC object (`BitWriter`, `VideoCaptureImpl`, … are not built on Linux) and
  fails to link; the static link the CLI gets only pulls the objects it uses.
- **The C++ toolchain is clang with libc++** (`tgcalls/CLAUDE.md`, "Linux Build"; the Dockerfile sets it). M159 does not
  compile against libstdc++, and upstream builds with libc++ only. Don't patch the fork for libstdc++.
