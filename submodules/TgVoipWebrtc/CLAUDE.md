# tgcalls library (TgVoipWebrtc)

The tgcalls VoIP library source, a submodule fork (`klaipher/tgcalls`, branch `nanogram`, renamed from `nanogram` on 2026-11-14, shared with the Mac and Android apps).
The repository rules are in the root `AGENTS.md`; the fork's own build, CLI and mass-test manual is `tgcalls/CLAUDE.md`
inside the submodule. The iOS Objective-C++ bridge (`Sources`, `PublicHeaders`, `tests`) lives in the fork's `ios/` directory; this package's BUILD reads it from there. One fork branch (`nanogram`) serves iOS, Mac and Android: a shared fix is one fork commit and the three pins move to it (no port step).
Every change here also gets an entry in the fork's own `CHANGELOG.md` / `NANOGRAM-CHANGES.md` (docs/fork-records.md).

Read the matching document before touching an area:

| Area | Document |
|---|---|
| macOS and Linux build, vendored WebRTC seams | docs/subsystems/tgcalls/build-macos-linux.md |
| SCTP signaling, writable gate, timers | docs/subsystems/tgcalls/sctp-signaling.md |
| InstanceV2CompatImpl (protocol 14.0.0) | docs/subsystems/tgcalls/instancev2-compat.md |
| GroupInstanceCustomImpl | docs/subsystems/tgcalls/group-custom-impl.md |
| GroupInstanceReferenceImpl (PeerConnection group calls) | docs/subsystems/tgcalls/group-reference-impl.md |
| Video pitfalls, known issues | docs/subsystems/tgcalls/video-pitfalls-and-known-issues.md |
| Call video/audio switches, review fixes | docs/subsystems/tgcalls/call-switches-and-review-fixes.md |
| Host tests and testbench | docs/subsystems/tgcalls.md |
| AV1 build pieces, video debug controls, signaling fast path, in-app screen share, shared audio device mixer, field trials, playout recording (upstream 13.5) | "Upstream 13.5 material" below |

## Upstream 13.5 material not yet split into docs/subsystems/tgcalls/

Upstream Telegram-iOS release-13.5 grew its single tgcalls CLAUDE.md with the sections below (verbatim, headings demoted
one level). Our layout keeps this file as the index above; when a section is moved into the matching
`docs/subsystems/tgcalls/*.md` document, delete it here and add its row to the table. Upstream's text describes
upstream's layout: where it names `PublicHeaders/`, `Sources/` or `tests/` of this package, ours is the fork's `ios/`
directory (`tgcalls/ios/...`); where it names upstream's WebRTC branch (`telegram-m159`) or the vendored `absl/` and
`dependencies/` trees, ours is the klaipher/webrtc pin with the official abseil module; Opus DRED is built out here
(`TGCALLS_OPUS_DRED` in BUILD, `shared/opus/opus-options.sh`).

### Host builds: NDEBUG, WEBRTC_IOS and DCHECKs (upstream's macOS build notes)

- **Host builds define `NDEBUG` in every compilation mode** (`debug_build` in `third-party/webrtc/BUILD` and here
  matches the iOS debug app only): the host tests, the tgcalls CLI and `Tests/BroadcastRunner` set `-DNDEBUG` in their
  own copts, and a binary whose parts disagree on `RTC_DCHECK_IS_ON` sees two layouts of one class (a stack smash, or an
  unresolved `UnreachableCodeReached`, under the `-c dbg` that `Make.py test` forces). absl follows the same select:
  its swiss tables change layout with `NDEBUG`, and a mismatch corrupts every `flat_hash_set`.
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

`third-party/webrtc/webrtc` is branch `telegram-m159`: `google/branch-heads/8154` (M159) plus nine commits, each
marked `TGCALLS SEAM` or `TGCALLS PATCH` in the source. `git log --oneline google/branch-heads/8154..telegram-m159` lists
them; when bumping WebRTC, carry each forward and drop one the moment upstream grows an equivalent.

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
| Opus DRED (`TGCALLS PATCH: Opus DRED`) | `api/audio_codecs/audio_decoder.{h,cc}`, `api/audio_codecs/opus/{audio_encoder_opus_config,audio_decoder_opus_config}.h`, `api/audio_codecs/opus/audio_{encoder_opus_config,decoder_opus}.cc`, `modules/audio_coding/codecs/opus/`, `modules/audio_coding/neteq/{neteq_impl,packet_buffer}.{h,cc}` | group calls' DRED (telegram-ios `docs/superpowers/specs/2026-11-26-opus-dred-group-calls-design.md`): the encoder's `dred_duration_10ms` and `fixed_packet_loss_percent` (a loss figure RTCP cannot move); libopus is built without its neural weights, so both configs carry `dnn_weights` (the blob `//third-party/opus:opus_dnn_weights`, kept by each instance since libopus reads it in place): no weights, or a blob `WebRtcOpus_DnnWeightsAreWellFormed` refuses (libopus crashes on one that does not parse), means no DRED; behind the field trial `WebRTC-Audio-OpusDred` the decoder runs at complexity 5 and `ParsePayloadWithGap` adds 10 ms frames rebuilt from a packet's DRED over the gap NetEq measured from missing sequence numbers (played late), at priority `AudioDecoder::kDredPriority` (2), kept out of NetEq's arrival statistics and of its FEC counters (`secondary_*`, the packet buffer's discards). The gap is measured only after a newer sequence number: a sequence restart (older number, newer timestamp) is followed without a rebuild, nothing is rebuilt when the packet arrives over 1 s later after the newest one than their timestamps are apart (a stale tail after a stall; a mute shows in the timestamps, so a loss right after an unmute is rebuilt), and the rebuilt 10 ms frames take at most half of the packet buffer's free room, so DRED causes no flush. Opus concealment (`WebRTC-Audio-OpusGeneratePlc`) stops after 1 s of a gap. The trial is not in `experiments/field_trials.py` (its generator wants an upstream bug). Tests: `opus_dred_encoder_test`, `opus_dred_decoder_test`, `neteq_dred_test` (`third-party/webrtc/tests/`); tgcalls' side is `group/GroupOpusDred.h`, built with `TGCALLS_ENABLE_OPUS_DRED` (Bazel only: a tgcalls built against another WebRTC sends and receives no DRED), with the weights from `GroupInstanceDescriptor::opusDnnWeights` (none: no DRED). 1:1 calls (`InstanceV2ReferenceImpl`) use the same patch without a fixed loss figure (libopus's adaptive mode) and `Descriptor::opusDnnWeights`: "Field trials: the process-wide string, and who reads it" below |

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
Rust; `third-party/webrtc/sframe` vendors cisco/sframe, which `pc/` uses unconditionally.

- 8 third-party BUILD files + 8 build shell scripts — added `darwin_arm64 -> macos_arm64` architecture support (opus, libvpx, ffmpeg, dav1d, mozjpeg, webp, libjxl, td)

### AV1: the build pieces

What AV1 in `InstanceV2ReferenceImpl` needs at build time. Its behaviour is in `tgcalls/CLAUDE.md`, "AV1 in
InstanceV2ReferenceImpl".

- **SVT-AV1** is vendored at v4.2.0 (upstream commit `9292ec8e32bce26f781f277ec8739b53426c4300`) in
  `third-party/svt-av1/SVT-AV1/`. The tree holds the CMake files, `Source/API`, `Source/Lib`, the `fastfeat` and
  `safestringlib` third-party directories it builds, and the licences.
  - The genrule `svt_av1_build` runs `build-svt-av1-bazel.sh` (CMake with Unix Makefiles, webp's pattern) and produces
    `libSvtAv1Enc.a`. `cc_library svt_av1` exports the header as `svt-av1/EbSvtAv1Enc.h`.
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
  land in the app.

### The call screen's video debug controls

Debug Settings ▸ "Call video debug controls" (`ExperimentalUISettings.callVideoDebugControls`) puts a panel on the 1:1
call screen (`CallVideoDebugOverlayView`, laid out by `CallControllerNodeV2`): the camera sender's codec and bitrate
overrides and the engine's latest `video stats` line, polled every second. A tap opens action sheets that set the codec
(auto, AV1, H265, H264, VP9, VP8) or the bitrate cap (default 1200, 150–5000 kbps) through
`PresentationCallImpl.setVideoSendOverrides` → `OngoingCallContext.setVideoSendOverrides` (kept and replayed when the
native context is created, as the AV1 power value is) → `Instance::setVideoSendCodecOverride` /
`setVideoSendMaxBitrateKbps`. They act on this phone's camera only, at once and without a renegotiation, and only on
call versions 10.0.0 and 11.0.0; the engine side is in `tgcalls/CLAUDE.md`, "AV1 in InstanceV2ReferenceImpl". The
setting is read when the call screen is created, and works in release builds.

### The first message travels with the COOKIE ECHO

The handshake is four one-way signaling legs (INIT, INIT-ACK, COOKIE ECHO, COOKIE ACK). With
`network_sctp_send_before_connected: true` from the server (off by default, for an A/B test;
`Options::sendBeforeConnected`), `SignalingSctpConnection::send` hands messages to
`DcSctpTransport` before the association is up, and dcsctp queues them and sends the first packet's worth with
the COOKIE ECHO (RFC 9260 §5.1). The caller's first messages (11.0.0's offer; 13.0.0's
NegotiateChannels offer, 340 bytes, and InitialSetup, 248) therefore reach the callee after three
legs instead of five, and 11.0.0 connects after four legs instead of six. Only the sender changes:
every receiver must accept DATA after a COOKIE ECHO, and dcsctp's receive path (`HandleCookieEcho`,
then `HandleData` in the same packet) is the one iOS 13.2 and Android 13.2.1 ship.

**Unchanged peers.**
- 11.0.0 has signaled over SCTP since it appeared (tgcalls `9a0b378`, 2022-05).
- Every receiver traced uses dcsctp:
  - iOS: WebRTC's factory defaults to it, tgcalls only ever sets `WebRTC-DataChannel-Dcsctp/Enabled/`, and the build
    has had no usrsctp since 2022-11.
  - Android: its factory creates only dcsctp, and 13.2+ uses it directly.
  - Desktop: tg_owt's factory creates only dcsctp.
- The 2022 fork's dcsctp already dispatched the DATA after a COOKIE ECHO.
- Not run end to end against a real older build: the CLI is one binary.

- **The queued data lives in the TCB until acknowledged.** A COOKIE ECHO that makes the socket drop
  its TCB (RFC 9260 §5.2.4 cases A and B: a restarted peer, or a peer whose INIT and INIT-ACK carry
  different tags) would discard it with nothing left to resend it. tgcalls peers do not produce B:
  the callee's `Connect()` runs synchronously when its transport turns writable, before it handles
  the caller's INIT, so it answers every INIT with its connect tag and the simultaneous open lands in
  case D (TCB kept).

- **One packet before the COOKIE ACK.** dcsctp sends nothing else until the COOKIE ACK (MTU 1191,
  COOKIE ECHO chunk 52 bytes). 11.0.0's first offers are 708–723 bytes (366 production callers),
  so the offer and up to two candidates fit. Whatever does not fit waits for the COOKIE ACK, as all
  of it used to.
- **A lost first packet is resent whole.** `CustomDcSctpSocket::OnCookieTimerExpiry` marks
  outstanding data for retransmission (`HandleT3RtxTimerExpiry`) before resending the COOKIE ECHO.
  Stock dcsctp leaves that data to T3-rtx, which `TransmissionControlBlock` skips while T1-cookie
  runs: the offer then went out only after the COOKIE ACK and a backed-off T3, ~1.25 s after its
  first send. A connection that sent nothing before the association has nothing outstanding there
  and behaves as before.

Check a build with `tgcalls_cli --mode p2p --version 11.0.0 --delay 400-400 --custom-params
'{"network_sctp_send_before_connected":true}' --log-file …` (only the caller's value matters): the
caller logs `sent data of N bytes before the association is up`, and the callee's
`processSignalingData` for the offer comes 1.2 s after start, not 2.0 s.

### The fast path: the first messages beside SCTP

Even with the offer in the COOKIE ECHO, 11.0.0 needs four legs (INIT, INIT-ACK, COOKIE ECHO + offer,
answer); 8.0.0 needs two. With `network_sctp_fast_path: true` (off by default, for an A/B test;
`Options::fastPath`), `SignalingSctpConnection` also sends every message at once in an envelope
straight on the signaling channel until its own association is up, so the offer and the answer
cross in one leg each and 11.0.0 connects as fast as 8.0.0. SCTP still carries every message and
stays the reliable, ordered copy; both options can be on together. The code is
`signaling_fast_path` in `SignalingSctpConnection.{h,cpp}`.

- **Who sends envelopes.** The caller, whenever the option is on. The callee only once it has
  received one: then it also sends envelopes for what it sent before (13.0.0's callee sends its ICE
  candidates at start; without them 13.0.0 took four legs). A peer without the fast path, or with
  it off, never gets one from a
  callee, and the presence of the caller's envelope is the whole negotiation: no server or version
  change.
- **What an older peer does with one.** The envelope looks like an SCTP packet that dcsctp rejects
  whatever its checksum options: ports 0/0, magic `TGFP` where the verification tag goes, a fixed
  non-zero checksum and a chunk header of length 0. The receiver treats it as the peer's first packet
  (the callee's handshake starts) and logs one `DcSctpTransport…OnError(error=PARSE_FAILED,
  message=Failed to parse received SCTP packet)` per envelope, a handful at call start (5 for an
  11.0.0 audio call); the call then runs over SCTP as before. PARSE_FAILED on *every* packet is
  something else: two peers speaking different framings (see "InstanceV2CompatImpl").
- **Delivery: once each, in the sender's order.** The envelope carries the message's position in the
  sender's `send()` order, and SCTP delivers every message in that order, so the receiver's j-th SCTP
  message is position j. `signaling_fast_path::Receiver` delivers each position once from whichever
  copy comes first, holds an envelope that arrives ahead of a gap until the gap fills (from an
  envelope or from SCTP), and drops the other copy after comparing it byte for byte. A copy that
  differs means the positions no longer line up: SCTP's is delivered, the mismatch is logged
  (`does not match the fast-path message at its position`) and SCTP passes straight through for
  the rest of the call. Envelopes go to positions below 64 only.
- **The invariant it rests on: every `send()` enters the SCTP stream, in order.**
  `OnReadyToSend` keeps a failed message and every one after it queued, in order; a message missing
  from the stream would shift every later position.
- **Android:** the caller's first envelope is the callee's first incoming message, the one Android
  13.2.1 drops when it arrives before the call's native instance exists (`VoIPService.onSignalingData`);
  then the call falls back to SCTP. iOS queues it (`CallSessionManager`) and delivers it after the
  native context, and the engine's `start()`, exist.

### What the options measure

CLI, p2p, time to Established, all calls connected unless noted; "both" is both options on:

| fixed one-way delay | off (today) | send before connected | fast path | both |
|---|---|---|---|---|
| 11.0.0, 150 ms | 0.93 s | 0.62 s | 0.32 s | 0.32 s |
| 11.0.0, 400 ms | 2.43 s | 1.63 s | 0.82 s | 0.82 s |
| 13.0.0, 150 / 400 ms | 0.93 / 2.45 s | | 0.32 / 0.82 s | |
| 18.0.0, 150 / 400 ms | 1.00 / 2.51 s | | 0.37 / 0.90 s | |
| 8.0.0, for reference (no SCTP) | 0.31 / 0.83 s | | | |

- Mixed pairings at 150 ms: a fast-path caller against a callee without it 0.93 s (as today), 0.62 s
  if the caller also sends before connected; a callee with it against a caller without it 0.93 s.
- 30% signaling loss, 150 ms, 60 calls each, 11.0.0: off p50 1.84 s / p90 3.10 s; send before
  connected 1.16 / 2.29 s; fast path 0.33 / 1.84 s; both 0.62 / 1.43 s (8.0.0: 0.32 / 5.17 s, 53/60
  connected within 10 s). At 30% loss the offer's and answer's envelopes both arrive in ~49% of calls,
  so the median sits at the edge of the two-leg bucket (31/60 and 28/60 calls there); above it "both"
  is faster, its SCTP copies arriving two legs earlier.
- Reordering (random 0–600 ms delay): 30 calls each with cameras at start, off and both, all with
  video both ways and no mismatch; 13.0.0 with cameras at start and mid-call, 20 each, the same.
  `android-late-cam`'s shape, 30 each: the callee received video in 23 calls off, 30 with both on
  (the offers no longer reach the callee together behind the handshake).
- The CLI's signaling bridge looks the target side up when a packet arrives and holds packets for a
  side main() has not wired yet; a packet emitted while the callee was being created used to vanish
  and cost an INIT retransmission (0.4 s).

`network_signaling_nosctp` drops the SCTP layer altogether (`ExternalSignalingConnection`, same
gzip + `encryptRawPacket` framing). It changes the wire, so every engine that speaks 13.0.0's
signaling must honour it: `InstanceV2CompatImpl` does wherever it runs that framing (13.0.0, or any
version under `network_kcp_experiment`); a side that ignored it sent SCTP INITs its peer could not
parse.

Key files:
- `tgcalls/v2/CustomDcSctpSocket.h/.cpp` — patched `DcSctpSocket` copy (timer backoff, `OnCookieTimerExpiry`)
- `tgcalls/v2/SignalingSctpConnection.h/.cpp` — `CustomDcSctpSocketFactory`, option plumbing, `Options::fromCustomParameters`, sending before the association, `signaling_fast_path`
- `tgcalls/v2/SignalingFastPathTest.cpp` (`//submodules/TgVoipWebrtc:signaling_fast_path_test`) — the envelope (dcsctp must reject it under every checksum option) and the receiver's ordering and duplicates

### The in-app screen share (`iosInAppScreencast`)

The iOS in-app capture's share connection runs on this engine when the call's main connection does (app side:
`submodules/TelegramCallsUI/CLAUDE.md`, "Engines"), and it encodes it as CustomImpl does:

- **Encoder**: `makeVideoEncoderFactory(_iosInAppScreencast, …)`, i.e. VideoToolbox H264 offered as constrained high
  5.2 (`640c34`) only, with screen-content rate control. The synthesized answer must name **the profile the local
  offer has** on our outgoing m-line (`offeredH264ProfileLevelId`): an answer with another H264 profile negotiates no
  H264, and the old hard-coded `42e01f` would also have held the hardware encoder near 27 fps at screen size. Incoming
  m-lines keep `42e01f`. With the AV1 switch a `Screencast` connection uses the AV1 screen-share factory instead and may
  send AV1 (tgcalls `CLAUDE.md`, "AV1 in group calls", its `GroupInstanceReferenceImpl` bullet: the answer's codec
  order, L1T3, and the descriptor's ID).
- **Layers**: two for a `Screencast` connection (as CustomImpl; one for an AV1 share in Single), three otherwise. `applyScreencastEncodingIfNeeded`
  sets `iosScreencastLayerParameters` for the outgoing track's frame size through `sender()->SetParameters`, after the
  first local description (the sender has its SIM encodings only then), after every renegotiation, when a track is
  attached and once a second (folding and rotation change the frame size); it writes only when the sender's
  encodings differ and logs `GroupRef: Screencast send parameters for WxH, applied: …`. Transport caps:
  `PeerConnection::SetBitrate` with CustomImpl's min, 400 kbit/s start and `iosScreencastTotalMaxBitrateBps()`.
- **Audio**: a `Screencast` connection starts unmuted, takes `addExternalAudioSamples` into a `FakeAudioDeviceModule`
  with `ExternalAudioRecorder` (`group/GroupExternalAudio.{h,cpp}`, shared with CustomImpl, pinned by
  `//submodules/TgVoipWebrtc:group_external_audio_test`) when no audio device hook is set, and turns voice processing
  off (echo cancellation, noise suppression, AGC, high-pass; no RNNoise post-processor), since it carries app audio.
- **A `Generic` connection with the flag** (CustomImpl ignores it there) is the app's debug "screen share as camera":
  its camera transceiver carries the screen capture with the same encoder, three layers and caps.
- **Probing**: `RTCConfiguration::media_config.video.periodic_alr_bandwidth_probing` (CustomImpl: the outgoing
  video channel's `cricket::MediaConfig`), and `GroupReferenceFieldTrials` answers `iosScreencastFieldTrial`'s
  `WebRTC-Bwe-ProbingConfiguration` (`skip_if_est_larger_than_fraction_of_max:0.9`) for this factory only. Those
  field trials answer nothing else: never the process-wide trial string, which the custom group engine of a ReplayKit
  share started mid-call and the 1:1 engines other than `InstanceV2ReferenceImpl` rewrite
  (`group_reference_field_trials_test`). Logged as
  `GroupRef: in-app screen capture, periodic bandwidth probing on …`. Why, and what it costs:
  `submodules/TelegramCallsUI/CLAUDE.md`, "Periodic bandwidth probes"; pinned against WebRTC's `ProbeController` by
  `//submodules/TgVoipWebrtc:screencast_probing_test` (a misspelled trial is otherwise ignored silently).

### The shared call audio device's mixer, and where broadcast audio attaches

Calls that share one audio device (`WrappedAudioDeviceModuleIOS` in `Sources/OngoingCallThreadLocalContext.mm`: a 1:1
call on hold beside a group call) each register their transport through a child module
(`WrappedChildAudioDeviceModule`). The list and the playout mix are `tgcalls_ios::SharedAudioDeviceMixer`
(`Sources/SharedAudioDeviceMixer.{h,cpp}`), pinned by `//submodules/TgVoipWebrtc:shared_audio_device_mixer_test`.
Its rules, fixed 2026-11-02 (before that the mix was inline in `NeedMorePlayData`):

- `nBytesPerSample` is the size of a **frame** (`AudioDeviceBuffer` passes `channels × 2`): the block is
  `nSamples × nBytesPerSample` bytes and `nSamples × nChannels` samples. The old mix summed only `nSamples` samples
  (half of a stereo block) and cleared `nSamples × nBytesPerSample × nChannels` bytes, twice the block in stereo.
- One active transport fills the block directly; none gives zeros with `nSamplesOut = nSamples` (a lone inactive
  transport used to play anyway); two or more are summed with saturation, the last active one supplying the
  timestamps. An empty list returns `nSamplesOut = 0`, as before.
- A child registers its transport **whether active or not** and joins the mix when activated (an inactive child never
  entered the list). Registering a transport replaces the child's previous one; the same transport is never listed
  twice. `isActiveByDefault || true` at the group context's call site stays as it was.
- Recording goes to every registered transport, active or not, as it always did; `PullRenderData` to the most recently
  registered one.

**Broadcast audio attaches per call, below this mixer**: the group context wraps its own child
(`BroadcastAudioChildModule`) or, with a device of its own, that device, with `broadcast_audio::wrapWithBroadcastAudio`,
so a core overwrites only that call's share of the mix. Never wrap the shared root: that would overwrite every call on
the device. A wrapper around a child must leave the child's transport list on `RegisterAudioCallback(nullptr)` and
before it is destroyed (webrtc's `ADMWrapper` never unregisters itself, and the shared device keeps pulling);
`BroadcastAudioChildModule` (`Sources/BroadcastAudioChildModule.h`) does. The core and its rules:
`BroadcastAudio/CLAUDE.md`.

### Field trials: the process-wide string, and who reads it

M159's WebRTC reads field trials only through each object's `Environment`; the process-wide string
(`webrtc::DeprecatedGlobalFieldTrials`) is the fallback of an `Environment` created without trials of its own, and it is
looked up at every read, not copied when an object is made. So an engine that sets it changes every running call whose
objects read it, from then on.

- **`InstanceV2ReferenceImpl` (10.0.0, 11.0.0) runs on its own trials** (`CreateP2PFieldTrials`, tgcalls
  `group/GroupOpusDred.h`: Opus DRED's two receive trials when the call has DRED, nothing else) in every `Environment`
  it creates: the PeerConnection factory, the network manager, the port allocator and the signaling SCTP
  (`SignalingSctpConnection::Options::fieldTrials`; null for the other engines, the process-wide string). It never
  sets the process-wide string; until 2026-11-26 it set `WebRTC-Audio-iOS-Holding/Enabled/` there, replacing a running
  custom-engine group call's trials (its 32/40 kbit/s audio allocation, DRED, `DiscardPacketsWithUnknownSsrc`).
- `GroupInstanceReferenceImpl` runs on its own (`GroupReferenceFieldTrials`). `GroupInstanceCustomImpl`, `InstanceV2Impl`,
  `InstanceV2CompatImpl` and `CallCoreHost` still set and read the process-wide string.
- **The iOS audio device always restarts its audio unit when an interruption ends** (`tgcalls_audio_device_ios.mm`,
  `HandleInterruptionEnd`), what `WebRTC-Audio-iOS-Holding` turned on. The device is shared by the calls and outlives
  them, so it reads no call's trials; it read the process-wide string, which every 1:1 engine set and the custom group
  engine's string lacks, so before 2026-11-26 whether it restarted depended on which call had started last.
- **Opus DRED in 1:1 calls** (`InstanceV2ReferenceImpl` only; design telegram-ios
  `docs/superpowers/specs/2026-11-26-opus-dred-p2p-calls-design.md`): `audio_dred` in the call's custom parameters
  (default on) and usable `Descriptor::opusDnnWeights`. The encoders get 1 s of DRED and the weights only (libopus's
  adaptive mode: DRED follows the loss WebRTC hears from the peer; FEC as negotiated), the audio sender's max bitrate
  is 64000 and the call's trials add `WebRTC-Audio-Allocation/min:48kbps,max:64kbps/`, so the audio floats between 48
  and 64 kbit/s with the bandwidth estimate (without DRED: 32 × 1024, which WebRTC's voice engine runs as a fixed
  allocation, min = max). The decoders get the weights. Under random loss the loss-based estimator holds the estimate
  at its floor, so the audio sits at 48 then (a device call at 17–24% loss: `Switch to HOLD. Bounded BWE: …`). Log:
  `InstanceV2ReferenceImpl: Opus DRED on, weights 1998208 bytes, audio 48000-64000 bps (caller)`. CLI:
  `tgcalls/tools/cli/CLAUDE.md`, "Opus DRED in 1:1 calls".

### Recording what a call plays (debug builds)

A debug build launched with `TG_CALL_PLAYOUT_WAV=1` writes everything `AudioDeviceIOS` plays, from each `StartPlayout`
to its `StopPlayout`, to `Documents/call-playout-<yyyyMMdd-HHmmss>.wav` in the app's data container: 16-bit PCM at
the playout rate, the final buffer of `OnGetPlayoutData` (after the shared device's mix, every call and participant
after NetEq, tones included). On a simulator the container is a Mac directory (`xcrun simctl get_app_container <udid>
ph.telegra.Telegraph data`); on a phone, `xcrun devicectl device copy from --device <udid> --domain-type appDataContainer
--domain-identifier ph.telegra.Telegraph --source Documents/<file> --destination <file>`. Launch: `SIMCTL_CHILD_TG_CALL_PLAYOUT_WAV=1 xcrun
simctl launch …` or `devicectl device process launch -e '{"TG_CALL_PLAYOUT_WAV":"1"}' …`. The call log says
`CallPlayoutRecorder: recording playout (…) to <path>` and, at the end, the seconds written and samples dropped.

The audio thread only copies into a 10 s ring (`platform/darwin/iOS/CallPlayoutRecorder.{h,cpp}`: no lock, allocation
or I/O there; what does not fit is dropped and counted); a writer thread drains it every 200 ms and rewrites the
header, so a file stays playable if the app is killed. Release builds compile the switch out. Test:
`//submodules/TgVoipWebrtc:call_playout_recorder_test` (host; the test file is excluded from the app's glob).
