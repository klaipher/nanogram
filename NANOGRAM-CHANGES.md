# How Nanogram for iOS differs from Telegram-iOS

Upstream: https://github.com/TelegramMessenger/Telegram-iOS, imported as one snapshot commit per `release-*` tag on the
branch `upstream` (now `release-13.5`, 91a390571; merged into `sync/13.5` as d1da73746). Ours: `main` (1345 commits ahead
of the 13.5 import on `sync/13.5`, 2026-12-02; most of the file count is the history-free import layout and generated files). Format: [docs/fork-records.md](docs/fork-records.md).
History of builds: [CHANGELOG.md](CHANGELOG.md). Last checked against `git diff upstream..main --stat`: 2026-11-05; claims re-verified against the code at 84398959e by an area-by-area audit on 2026-12-01 (stale and wrong claims corrected, undocumented differences added below). Updated for the 13.5 merge on 2026-12-02 from the merge's resolver, reviewer and follow-up reports (entries marked "13.5"; see "Differences added or changed by the 13.5 merge").

This file is a first version assembled from docs/local-development.md, CHANGELOG.md and the former CLAUDE.md. Entries
marked (check) were not re-verified against the code; correct them on the next change in that area.

### Build speed and disk use
- What: Bazel 9.3 with APFS copy-on-write disk cache, `--watchfs`, extensions skipped by default, host tools at
  `-O0`, parallel native builds (CMake + Ninja `--parallel`; libvpx and FFmpeg `make -jN`), CMake/Ninja/Meson as external repos,
  generated inputs written only when changed (`FileSync.py`), Xcode/SDK identity in genrule keys (`NANOGRAM_XCODE_ID`), shallow submodules, history-free repository, shared bounded
  caches, cache cleanup after build commands. SHARED-APPLE-CPU-1 outline atomics: resolved by the iOS 26.0 floor (inline LSE atomics,
  `tools/dev/tests/test_min_os.py`); `-moutline-atomics` does not link on Darwin (helper symbol names differ), so never add it.
- Why: local builds on one 32 GB laptop with a full disk.
- Where: `.bazelrc`, `versions.json`, `MODULE.bazel`, `tools/dev/tg`, `tools/dev/cachegc/`, `build-system/Make/`.
- Upstream: no (their CI uses other trade-offs).
- Sync: expect conflicts in `MODULE.bazel(.lock)`, `versions.json`, `.gitmodules`; see docs/local-development.md "Keeping up with upstream".

### Rust libraries: one archive (iOS), hardware AES in the Mac's archive (2026-12-02)
- What: iOS links all of its Rust (MTProto engine FFI, wallet-engine, tlottie, tinyasr, tinylid) through ONE
  `rust_static_library`, `//third-party/nanogram-rust:nanogram_rust_archive` (crate root `ios.rs`); the five crates are
  `rust_library` targets and their objc_library wrappers depend on that archive. Upstream has one `rust_static_library`
  per library. The Mac's single archive (`third-party/nanogram-rust`, Cargo) gets `--cfg aes_armv8` from
  `third-party/nanogram-rust/.cargo/config.toml`.
- Why: `release_arm64` passes rules_rust `lto=fat` (as upstream does), which LTO-s every `rust_static_library` on its
  own: five internalized copies of std, +750 KB of `__text` against one archive, and ld's duplicate-symbol warning for
  `_rust_eh_personality`. On the Mac, without the cfg the `aes` crate fell back to software AES: 13x the CPU time for
  media downloads (CHANGELOG.md, Unreleased).
- Where: `third-party/nanogram-rust/{BUILD,ios.rs,.cargo/config.toml,Cargo.lock}`, `third-party/mtproto-engine/BUILD`
  (fork), `third-party/wallet-engine/BUILD`, `submodules/tlottie/BUILD`, `third-party/tinyasr/BUILD`,
  `third-party/tinylid/BUILD`, `MODULE.bazel` (repin comment), docs/subsystems/mtproto-rust-engine.md,
  `submodules/MTProtoRustEngine/CLAUDE.md`, `third-party/tinyasr/CLAUDE.md`.
- Pin: `third-party/mtproto-engine` is klaipher/mtproto-engine `nanogram` (was the official TelegramMessenger
  repository), listed in `shared/shared-libraries.json` as a fork with base official main 39ca2bc4; the fork carries the
  Nanogram measurement harness (`bench/nanogram-perf.sh`, `bench-stats`) and the iOS build files. Upstream engine bumps
  merge official main into the fork's `nanogram` and move the manifest commit with the pin.
- Upstream: partly. Telegram's release build has the same duplicated std across its three Rust archives; the BUILD
  change could go upstream without the speech libraries.
- Sync: when upstream touches the Rust BUILD files or adds a Rust library, keep each crate a `rust_library` linked through
  the one archive (add it to `ios.rs` and the archive's deps). Check a release build with
  `third-party/mtproto-engine/scripts/verify-ios-link.sh <unstripped TelegramUI>` (one std, no duplicated std
  functions, ARMv8 AES and SHA-256), and `nm` the archive for every header's functions.

### Strictness and guardrails
- What: new modules use `strict_swift_library` (Swift 6 mode, warnings as errors); SwiftLint on changed lines; pre-push
  hook; crash guardrails (no runtime-trap removal flags); parity gate with the Mac app.
- Where: `build-system/bazel-utils/swift_strict.bzl`, `tools/dev/lint/`, `tools/dev/parity/`, `docs/guardrails.md`.
- Upstream: partly (strict modules could be offered; the tooling is ours).
- Sync: none; tests in `tools/dev/lint/tests`, `tools/dev/tests`.

### Security hardening
- What: minimal entitlements per extension, optional Enhanced Security entitlements (on for TestFlight builds since the three App IDs have the capability; verified before each upload), hardened C-family flags,
  Lockdown Mode policy (`submodules/HardenedMedia`), code-block highlighter recursion bound (`third-party/libprisma`),
  WebRTC fork with security and crash fixes ported from tg_owt (upstream 13.2's own webrtc pin 590a8b23 already carries the CVE-2026-9119 fix; the login-part check in `UrlWhitelist` is upstream code now). Since 13.5 the fork is on M159, which has 11 of those 12 fixes itself (only ours that M159 lacks are carried), and libsrtp is v2.8.2 (Telegram 13.5 ships v2.8.0; v2.8.2 fixes an out-of-bounds read on short GCM+MKI packets).
- Why: owner's security review (2026-11-04); remote DoS and key-handling findings.
- Where: `Telegram/entitlements.bzl`, `submodules/HardenedMedia`, `third-party/libprisma`, `.bazelrc`, `third-party/webrtc` (fork).
- Upstream: partly (libprisma and WebRTC fixes yes).
- Sync: libprisma is klaipher/libprisma `nanogram` (pin in `shared/shared-libraries.json`), which carries `TokenizeStats`/`TokenizeLimits`.

### Message widgets gates (13.2, 13.5)
- What: upstream's message widgets (a bot's HTML/CSS/JS) are on by default there, run in the app's process until the server's `ios_widgets_isolation` moves them to the 13.5 WidgetRuntime extension, and are switched off only by the server. Here (owner, 2026-12-02, replacing the hard-off of 2026-12-01) they are a normal user switch, off by default: Settings ▸ Nanogram Features ▸ Bot Widgets (`NanogramFeaturesController`, footer: they run in a separate, sandboxed process), stored by `MessageWidgetLocalSettings.setWidgetsEnabled` under a new key, `nanogram.messageWidgets.enabled.3`, so an "on" stored by an earlier build (`.enabled`, or `.enabled.2` from the Debug Settings switch, retired with ids 88/89) does not apply; `widgetsRun()` reads it. When on, widgets run only in the runtime extension, never in the app's process: `MessageWidgetIsolation.requiresExtension` treats the server's mode as `isolate-or-disable` in the app, so the placement is `.extension` where the extension exists and `.disabled` (the pill) elsewhere (a build without `WidgetRuntime.mobileprovision`, iOS < 26, the iPhone app on a Mac or visionOS); the server's kill switch still turns them off. The floor is lifted only in the WidgetHarness (`runWidgetsInThisProcess()`, in-memory, never stored) and per test (`inProcessAllowedForTesting`), where upstream's placement applies. The wallet for widgets stays off in the app whatever is stored (`walletRuns()` needs the harness's process flag; no screen offers it). `Telegram/BUILD` embeds the extension (`<app>.WidgetRuntime`, Enhanced Security entitlements) and its extension point (`Extensions/Nanogram.appexpt`, `host_executable = "Nanogram"`) exactly as upstream, when `telegram_has_widget_runtime_extension` (Make.py: the profile exists). A widget message that cannot run shows the unsupported-content pill with the reason (`chatMessageWidgetPillReason`: no extension here; the switch is off, with "Turn them on in Settings > Nanogram Features."; Lockdown Mode; otherwise "can't show this bot widget", `Chat.BotWidget.Pill*`) and an inert OK button; upstream's pill says "Update" and opens the App Store page (Telegram's `appstore_id`). The other gates stay: Lockdown Mode (`HardenedMediaPolicy.allowsMessageWidgets`) and the crash sentinel (`MessageWidgetCrashSentinel`: a source running when the app last crashed starts stopped, the static "Widget stopped" badge, for 7 days). `chatMessageWidgetRenderingEnabled` reads upstream's `MessageWidgetAvailability.renderingEnabled` (server kill switch and the placement; its parameter is still named `serverKillSwitchEngaged`) and our two offs. History: off by default since 2026-11-11 (tg-widget-rce: Telegram 13.2's engine had a published zero-click remote code execution in the app's process; our engine forks carry the memory-safety fixes since then), off in every build 2026-12-01 (App Review 5.6: the only switch was in Debug Settings), the extension not embedded from f3403096c until 2026-12-02. The runtime itself is upstream's 13.5 code on our twidget/widget-sandbox/quickjs forks (see "Shared native libraries, stage 2").
- Where: `chatMessageWidgetRenderingEnabled`, `chatMessageWidgetPillReason` and `chatMessageWidgetPillStrings` (`ChatMessageWidgetBubbleContentNode`; the bot profile widget page reads the same gate: `ProfileScreen.updateWidgetPage`, `botProfileIsWidgetPage` in `SharedAccountContext`, where upstream reads `MessageWidgetAvailability.renderingEnabled`), `MessageWidgetLocalSettings` (`widgetsEnabledKey`, `widgetsRun`, `walletRuns`, `runWidgetsInThisProcess`), `MessageWidgetIsolation` (`requiresExtension`, `extensionAvailable`, `allowInProcess`), `NanogramFeaturesController` (Bot Widgets), `Localizable.strings` (`NanogramFeatures.BotWidgets.*`, `Chat.BotWidget.Pill*`), `Telegram/BUILD` (`WidgetRuntimeExtension` in `extensions`, `_ExtensionPoint` in `resources`), `MessageWidgetWalletAvailability.isReady`, `MessageWidgetRegistry` (sentinel), `HardenedMedia`, `Tests/WidgetHarness` (`runWidgetsInThisProcess`).
- Why: a widget is sender code; in the app's process a bug in the engine is a bug in the app (tg-widget-rce), while the extension is a separate, sandboxed process with Enhanced Security (memory tagging enforced), so the app gets nothing from a compromised widget. Off by default and visible (App Review 5.6: no hidden features); the hardened libc++ build may trap where upstream's build is silent; the wallet path has never run end to end upstream (review up132 I3, W1-W3).
- Upstream: no.
- Sync: expect small conflicts in `MessageWidgetRegistry.swift`, `MessageWidgetWalletAvailability.swift`, `MessageWidgetIsolation.swift` (`currentPlacement`'s floor), the bubble node's `chatMessageWidgetRenderingEnabled`, pill text and pill action, and the two profile widget page gates (keep them on `chatMessageWidgetRenderingEnabled()`); the `Telegram/BUILD` embedding lines are upstream's again (keep `host_executable = "Nanogram"`). A new upstream placement or mode must keep `.app` impossible in the app while `requiresExtension` holds. Tests: `MessageWidgetTests` (`LocalSettingsTests`, `WalletAvailabilityTests`), `ChatMessageWidgetBubbleContentNodeTests` (`MessageWidgetRenderingGateTests`), `//Tests/WidgetHarness:WidgetHarnessTests`.

### Shared core with the Mac app
- What: this repository is the Telegram core of Nanogram for macOS; Mac-only behaviour sits behind `#if os(macOS)`;
  `native-libs.json`, module settings table, parity gate, shared cache policy.
- Where: `docs/mac-core-paths.txt`, `tools/dev/parity/`, `tools/dev/native/native-libs.json`, `tools/dev/cachegc/`.
- Upstream: no.
- Sync: a change to a shared path needs the Mac `tg core-bump`; the pre-push hook reminds.
- - SwiftMath (W7): iOS `third-party/SwiftMath` is the single tree; the Mac's hardening (parse depth, table limits, authoring API, render size caps) was ported here first. Since 13.5 the nesting limit is upstream's 16 (ours was 64) on both apps, so formulas nested 17 to 64 deep draw as source text; `third-party/SwiftMath/VENDOR.md` (upstream's file) lists the Mac-port changes we keep (8573a7d7f; 6a97e2b36). `upstream-sync.json` treats SwiftMath as kept in the tree (`kept_in_tree`). Sync: the Mac Package.swift points at these sources and reads fonts from `submodules/TelegramUI/Resources/Fonts` (byte-identical to its old copy).
- - VP9Hardware (W7): the Mac references `submodules/AnimatedStickerNode/VP9Hardware` for the decoder, demuxer, both tests and the two WebM fixtures; its sticker reader (`VP9HardwareStickerReader`) stays Mac-only on `YuvConversion`.
- - QR Studio (W7): shared logic in `submodules/TelegramUI/Components/QrStudioLogic` (source set; iOS and Mac compile the same files); views, look colours and sticker decoders stay per app. Sync: a change in QrStudioLogic needs the Mac core bump and a Mac build.
- - SceneEffects (W7): the Mac uses the iOS DiamondGeometry, DiamondAnimation, both Metal sources and LiquidGlassSurfaceReleasePolicy; views and Metal bundle glue stay per app.
- - Shared libraries final state (W6): `shared/shared-libraries.json` has one source and one commit per library; BoringSSL is the klaipher/boringssl fork submodule. The Mac copy of `docs/mac-core-paths.txt` and `native-libs.json` must equal these files byte for byte at the core pin. 13.5 adds `share third-party/lean-runtime` (TelegramCore's Package.swift depends on SyncCore, which links it) and `share third-party/svt-av1` (tgcalls' AV1 encoder) to `docs/mac-core-paths.txt` (57c255b0d); tinyasr and tinylid are iOS-only. Upstream 13.5's Package.swift files depend on `packages/SharedCore`, which the Mac must have before it takes this core.

### Calls (tgcalls, WebRTC forks)
- What: tgcalls runs from `klaipher/tgcalls` `nanogram` (renamed from `nanogram-shared` on 2026-11-14; iOS, Mac and Android pin the same commit), WebRTC from
  `klaipher/webrtc` `nanogram` (one pin for all three apps), runtime switches (`CallsRuntimeSwitches`), CallKit/Siri call-back fixes,
  Phone Recents switch.
- Where: `submodules/TgVoipWebrtc/`, `third-party/webrtc/`, `.gitmodules`. Records of the forks live in the forks.
- Third-party under WebRTC (W5.3; 13.5): abseil is the Bazel module `abseil-cpp` (MODULE.bazel + .bazelignore, `local_path_override` into the fork's `third_party/abseil-cpp`, now d9b93ccc, Chromium's M159 roll, pristine; the dep has no version because that checkout's module says "head"; Telegram 13.5 vendors the same revision with Chromium's `ABSL_OPTION_HARDENED 1`, ours has hardening off, an open owner decision); libsrtp (v2.8.2, 448c27f9), crc32c, pffft, rnnoise-vad, fft4g and, new in M159, sframe (cisco/sframe 6a37f061, `:sframe`) come from the fork's `third_party/` and `common_audio/third_party/`; only `third-party/webrtc/config/crc32c/crc32c_config.h` is iOS glue. `third-party/webrtc/BUILD` is upstream's 13.5 BUILD with these in-package targets instead of upstream's vendored copies, and `-Iexternal/abseil-cpp+`. Sync: bump the fork pin, nothing else to port; if Apple Clang rejects abseil's lifetimebound use the fork's `nanogram/apply_abseil_workaround.sh`. Known gap: host `-c dbg` builds compile WebRTC and tgcalls with NDEBUG and abseil without it (`docs/subsystems/tgcalls/build-macos-linux.md`).
- 13.5: webrtc is M159 (klaipher/webrtc 645ecea72 = Telegram's telegram-m159 f52456fd65 merged with our changes since 590a8b23) and tgcalls is Telegram's 9437d612 merged (6f200ed7): the legacy 2.7.7/5.0.0 engine and tgcalls' livestream player are gone upstream, so our livestream decode savings went with them and the `setLivestreamHardwareDecoding` switch does nothing. The bridge lives only in the fork's `ios/` (the app-side copies 13.5 added under `submodules/TgVoipWebrtc/{Sources,PublicHeaders,tests}` are deleted, 638be2918). Upstream's top-level tgcalls `Tests/` is our `tests/` (`tests/camera_frame_rotation/`), because the two names are one directory on case-insensitive APFS. The app's TgVoipWebrtc glob leaves out `platform/darwin/**/*Test.cpp` (upstream compiles `H265RoundTripTest.cpp`, which has a `main()`, into the app library). Opus DRED (group calls, 1:1 protocols 10/11) is built out: `TGCALLS_OPUS_DRED = False`, `NanogramOpusDred.nativeAvailable = false` (no weight download, no join wait), libopus `OPUS_DRED=OFF`, and the webrtc DRED host tests are manual; turning it on is an owner decision listed in CHANGELOG.md (13.5 merge). The video-call speaker rule is upstream's `CallVideoAudioOutputDecision` with our 3-attempt limit; upstream's screencast audio converter replaced ours.
- Upstream: partly. Sync: `docs/subsystems/tgcalls.md` and `docs/subsystems/tgcalls/*.md` (one `nanogram` branch, three pins; the iOS bridge is the fork's `ios/` directory; `submodules/TgVoipWebrtc/CLAUDE.md` is an index again, 10ae28d86). Both forks contain Telegram 13.5's engine changes (webrtc f52456fd65 merged; tgcalls 9437d612 merged, see the forks' NANOGRAM-CHANGES.md); before 13.5 they carried 13.2's (webrtc 590a8b23, tgcalls c1de0882); the superproject BUILD carries Telegram's `content_negotiation_test`, `signaling_sctp_options_test` and `compat_signaling_framing_test`. tgcalls pin: 35642a41 (2026-11-30): `InstanceV2CompatImpl` (14.0.0) is Telegram's c1de088 file plus their e245ec7 (14.0.0 speaks 8.0.0's signaling wire, because the server pairs a 14.0.0 end with an 8.0.0 end), with only our log redaction, int64 log timestamps, bitrate history, audio-levels callback and debug-logging switch on top. Sync: keep 14.0.0's framing equal to Telegram's (`CompatSignalingFraming.h`); a 14.0.0 that frames differently from official clients fails every call the server pairs it into.

### 1:1 call audio on lossy networks (shared tgcalls, WebRTC, libopus; 2026-12-01)
- What: protocols 8.0.0, 9.0.0, 12.0.0 and 13.0.0 (InstanceV2Impl) send 20 ms Opus packets instead of upstream's 60 ms, and every 1:1 engine conceals lost packets with libopus's deep PLC (NetEq asks the decoder through `WebRTC-Audio-OpusGeneratePlc`, the decoder runs at complexity 5). The peer needs nothing: the sender picks its packet length and the concealment is local.
- Where: tgcalls `tgcalls/AudioLossPolicy.h` and the three V2 engines (fork 6c3020a6; on 13.5's tgcalls since 6f200ed7: InstanceV2Impl and CompatImpl set the trial with `DeprecatedGlobalFieldTrials::Set` after the custom parameters, and InstanceV2ReferenceImpl, which ignores the process-wide trials since 13.5, answers it through a `NeuralPlcFieldTrials` wrapper), WebRTC `audio_decoder_opus.cc` decoder-complexity patch (fork 6107c2d6; on M159 since 645ecea72 it reads the trial through `FieldTrialsView`, runs after Telegram's DRED setup and never goes below DRED's complexity 5), `shared/opus/opus-options.sh` (deep PLC no longer cancelled), `third-party/opus/BUILD` comment, `submodules/TgVoipWebrtc/BUILD` `audio_loss_policy_test`.
- Why: CLI testbench, PESQ wide-band at 15% loss: 8.0.0 1.65 -> 3.08, 13.0.0 1.70 -> 3.16, 14.0.0 2.83 -> 3.23 (0% unchanged). Cost: ~+16 kbit/s of headers each way and ~+9% call CPU on the host for 20 ms (14.0.0's cost already), deep PLC within noise, about +1.5 MB of weights.
- Upstream: no (60 ms on every branch; Telegram 13.5 adds DRED on M159, which Nanogram builds out). Sync: keep; after a WebRTC or tgcalls bump check that the trial string still reaches the decoder (`tests/audio_loss_policy`, call logs show `WebRTC-Audio-OpusGeneratePlc`); see the forks' NANOGRAM-CHANGES.md. Rollback: custom parameter `audio_neural_plc: false` for the concealment, `audioloss::kOutgoingOpusPacketMs` for the packet length.

### Rust MTProto engine, network
- First-response timeout (MtProtoKit, 2026-11-08): a fresh direct TCP connection waits max(3 s, 10 × its setup time) for its first
  byte instead of upstream's fixed 12 s (`MTTcpResponseTimeoutPolicy`, `MTTcpConnection`). Shared with the Mac. Upstream: 12 s.
  Sync: keep the `_connectStartTime` / `_connectDuration` / `_receivedAnyData` bookkeeping and the policy call when merging MTTcpConnection.
- Upstream 13.2 ships the Rust engine itself (`submodules/MTProtoRustEngine`, same `third-party/mtproto-engine` pin da4b2170),
  network telemetry and the WEB proxy carrier. Ours on top: Network.framework TCP keepalive 30 s idle / 10 s interval / 3 probes
  (upstream 5/5/2, `configureNetworkFrameworkTcpOptions` in `NetworkFrameworkTcpConnectionInterface.swift`); FetchV2 runs fast
  downloads on MtProtoKit too and asks for CDN only on Rust (`fetchDownloadMode`); a lost answer (`PROTOCOL_ERROR_ANSWER_LOST`)
  is re-sent up to 3 times and then fails, and a `safeToRepeat` call is re-sent without limit with a growing delay
  (`rustEngineLostAnswerAction`; upstream keeps such a call waiting); MtProtoKit: `MTSessionInfo` message-id sets are a sorted
  window of 2000 ids (an older id counts as seen), container mappings pruned after 1 h, one shared availability poll on iOS and
  `nw_path_monitor` on macOS, `MTTimer` leeway min(10%, 1 s), the transport-scheme `lastResponseTimestamp` written at most every
  10 min; Low Data Mode Wi-Fi counts as cellular for automatic downloads (`NetworkType.swift`).
- Rust engine fork (2026-12-02, owner-approved): `third-party/mtproto-engine` comes from klaipher/mtproto-engine, branch
  `nanogram` (based on Telegram's 39ca2bc4; `.gitmodules` url and branch, `tools/dev/upstream-sync/upstream-sync.json`
  fork_url/fork_branch). The fork's own records (`NANOGRAM-CHANGES.md`, `CHANGELOG.md` at its root) list what differs;
  first: the measurement baseline (`bench/nanogram-perf.sh`, the bench's kernel counters, the `bench-stats` feature,
  off in app builds). Upstream: Telegram's engine without these. Sync: `tg sync-upstream` merges Telegram's engine
  into the fork branch like tgcalls/webrtc; `shared/shared-libraries.json` must list the fork (kind fork, branch
  `nanogram`) and its commit; run `cargo test --workspace` in the engine and `bench/nanogram-perf.sh --aa --rounds 1`.
- Rust engine gzip_packed (2026-12-02, through the klaipher/mtproto-engine fork): the engine's flate2 uses the system zlib
  (`zlib` feature, Apple's libz) instead of miniz_oxide, and `gunzip` inflates in one call into one buffer; about half the
  instructions per answer byte. iOS build side: `MODULE.bazel` (flate2 spec, libz-sys `gen_build_script = "off"`), the
  engine's `BUILD` links `libz`, `third-party/nanogram-rust/Cargo.lock` (Mac). Upstream: Telegram's engine uses miniz_oxide.
  Sync: the fork's NANOGRAM-CHANGES.md "gzip_packed through the system zlib"; after a repin keep the libz-sys annotation and
  run `third-party/mtproto-engine/scripts/verify-ios-link.sh` on a linked binary (check 4).
- Where: `submodules/MtProtoKit`, `submodules/MTProtoRustEngine/Sources/MTProtoRustEngineMapping/RustEngineMapping.swift`,
  `submodules/TelegramCore/Sources/Network/`, docs/subsystems/mtproto-rust-engine.md, docs/subsystems/network-telemetry-and-web-proxy.md.
- Upstream: no for the items above. Sync: tests `RustEngineMappingTests` and the MtProtoKit tests for the session window, availability poll and timer leeway.
- Rust engine idle wake-ups (2026-12-03, klaipher/mtproto-engine `nanogram`):
  the engine's reactor threads wake only for work that is due. Usage reports ride on turns a thread is awake for
  anyway; a thread without an open connection sleeps until its nearest deadline or a command (Telegram's engine
  looks every 60 s); while a ping waits, the probe samples the kernel send queue every 0.25 s from the start only for
  a backlog of 16 KB or more, and for a smaller one only once the pong is late (Telegram's: from every ping until its
  pong); idle sessions sharing a thread send a ping or acks that are due soon together.
  What, how and sync notes: the engine's `NANOGRAM-CHANGES.md` ("Idle wake-ups") and `docs/protocol-coverage.md` §18;
  numbers: CHANGELOG.md. Upstream: no. Sync: in the engine `cargo test --workspace`, `mtproto-bench run --suite
  nanogram-idle` and `--suite nanogram-idle-links` against the previous pin.
- Transfer sessions stay offline (2026-12-02, iOS and Mac, shared core): `Download` (downloads, uploads, `background()`) no
  longer forwards `Network.isUserOnline` to its session; only the main session follows the user. Upstream forwards it to
  every worker, and on the Rust engine an idle online worker pings about every 2 s until its 60 s idle close. A transfer in
  progress keeps the engine's fast liveness through `was_busy`; MtProtoKit ignores the flag. Where: `Download.swift` (init
  without `isUserOnline`), `Network.makeWorker`. Upstream: yes, forwards it. Sync: keep `Download.init` free of
  `isUserOnline` and its `setOnline` subscription when merging `Download.swift`/`Network.swift`; test `WorkerSessionOnlineTests`.

### Rust MTProto engine: hot path (klaipher/mtproto-engine fork)
- What: the engine (`third-party/mtproto-engine`, klaipher fork) decrypts with AES-IGE in vector registers and hashes
  msg_key while decrypting, hashes client-made ids without SipHash, copies received and sent bytes fewer times, asks
  the kernel for the send queue only when it can have changed, keeps its per-pump buffers, and formats its per-call
  query trace only when the host keeps Info lines. The Swift wrapper installs that filter: `rustEngineLogFilter` in
  `RustEngineRuntime.swift` via the new C function `mt_engine_set_log_filter` (same rule as `rustEngineLogCallback`).
- Why: CPU and battery (owner, 2026-12-02). Small calls -40% instructions, downloads -26 to -40% cycles (CHANGELOG
  Unreleased, "Rust MTProto engine: the same work for about a quarter less CPU").
- Where: `submodules/MTProtoRustEngine/Sources/MTProtoRustEngine/RustEngineRuntime.swift`,
  `submodules/MTProtoRustEngine/CLAUDE.md`; in the engine: its NANOGRAM-CHANGES.md (three entries) and CHANGELOG.md.
- Upstream: yes for the engine changes (no behaviour change); the Swift filter needs the engine's new C function.
- Sync: keep `rustEngineLogFilter` equal to `rustEngineLogCallback`'s rule (a stricter filter loses network-log lines);
  engine: `cargo test --workspace` (`query_trace_log`, `ffi.rs` `log_filter_decides_whether_the_query_trace_is_formatted`,
  `message::tests::piecewise_decrypt_and_hash_matches_one_pass_reference`); re-measure with
  `bench/nanogram-perf.sh --candidate`.

### Rust MTProto engine: ping cadence (iOS, and the Mac through the shared core; 2026-12-02)
- What: the engine pings at the round trip (tdlib's online timing) only while an answer is awaited. With nothing awaited the online main session pings every 15 s, cuts after 33 s without a packet and gives the server 35 s with every ping (also while busy); every other session idles on the offline timing (60-65 s, 135-140 s) whether or not the app is online. The first query after idling takes a ping along. Upstream (TelegramMessenger/mtproto-engine 39ca2bc4) pings every session told it is online about every 2 s.
- Why: battery. The cellular radio never idled while the app was in front (owner's iPhone, build 202612021030).
- Where: `third-party/mtproto-engine` `crates/mtproto-core/src/session/mod.rs` (`ONLINE_IDLE_PING_INTERVAL`, `ONLINE_IDLE_PING_DISCONNECT_DELAY`, `uses_fast_liveness`, `idles_online`, `server_disconnect_delay`, `flush_packet`), tests `crates/mtproto-core/src/session/ping_cadence_tests.rs`, engine docs `protocol-coverage.md` L01/L02/L03/L05. Commit 8c05965a, merged into the fork's `nanogram` (engine records: its NANOGRAM-CHANGES.md "Ping cadence").
- Upstream: partly (the engine change could be offered as is; it deliberately leaves tdlib's online timing, which upstream mirrors).
- Sync: Telegram's engine is merged into the fork's `nanogram` (`tg sync-upstream`), then `cargo test -p mtproto-core` (`session::tests::ping_cadence`) and `cargo test -p mtproto-engine` in `third-party/mtproto-engine`; W04 of the idle wake-ups sends pings early through `may_ping`/`ping_due_at`, so rerun `mtproto-bench run --suite nanogram-idle` when either changes.

### Composer and rich text
- What: the rich-text editor (`RichTextEditor`), the InputDec engine, InstantPage V2 and message widgets are Telegram's (all in
  upstream 13.2). Ours is the composer typing path only: `ChatInputTextNode.replaceChangedRange` (attribute-safe range diff), a
  cached first-responder search, the emoji data built after a typing pause (`InputDataStartGate.focusPrewarmWait`), and the
  `DeleteBurstTracker` log (489139c31, 13143c8a9).
- Where: `Chat/ChatInputTextNode`, `Chat/ChatTextInputPanelNode`, `ChatRichTextInputNode`; docs/richtext-composer.md, docs/subsystems/inputdec-engine.md, docs/instantpage-richtext.md.
- Upstream: yes for the editor, InputDec, InstantPage V2 and widgets; no for the typing-path items.
- Sync: re-apply `replaceChangedRange` if upstream changes how `ChatInputTextNode` updates its storage.

### Storage, media, performance
- What: MediaBox / SQLite write accounting, HLS single write, GPU sticker paths (Debug Settings "Stickers: renderer": CPU / GPU for large / GPU for all, 5f0ec6522), animation cache decoding, per-module
  `-O`, timer and wake-up reductions.
  Cache walkers (time-based cleanup scan, automatic cache eviction) run at most once a day, not in the first minute
  after launch, with the last run kept in the StorageBox metadata; cache touches write `utime` only for files older than the
  shortest keep time in effect (`CacheTouchPolicy`);
  `debug_measureTimeToFirstEvent` is DEBUG-only; the media player timer has a tolerance and stops when paused;
  hardware VP9 sticker counters and session release when hidden or once the frame cache is complete;
  the MediaBox open-handle table evicts the least recently used handle (upstream: the oldest opened) and Postbox logs
  which transaction call sites append the most WAL frames; the direct-fetch lookahead thread is woken only when its
  buffer needs a refill (upstream: on every position update); Postbox decodes message text from memory without a
  `Data` copy; the universal software video source reads complete files through one handle.
  Gift grids (store, profile, options) cache their animations at the pixels the cell shows, not four pixels per displayed point,
  and start the conversion only for a cell that stays 0.35 s (`AnimationCacheWritePolicy`; upstream converts at
  once at 2x the displayed size); Postbox skips byte-identical writes of preferences, item cache entries, cached peer data, peers, ordered item lists,
  thread summaries and story states, and checkpoints
  the WAL at 3000 frames (upstream: SQLite's 1000), `journal_size_limit` 24 MB.
- Where: docs/subsystems/media-io.md, docs/subsystems/media-decode-and-voice.md, docs/performance/.

- Chat photos decode complete JPEGs at the drawn size (`ImageDecodeSizing`, used by `PhotoResources`), the photo picker issues thumbnail requests off the main thread, and `ChatHistoryListNode.processDisplayedItemRangeChanged` caches its whole-history scan per history view (all three differ from upstream; round 3, iOS UI performance).

- The new photo picker grid (MediaGrid, Telegram 13.2) runs with the iCloud thumbnail lane off, a background thumbnail filler that runs only while a library picker is open (foreground, not in Low Power Mode or at serious thermal state, 4 requests at a time), a 60,000 thumbnail cap on the store, requests issued off the main thread, a single image delivery for cells under 512 px, and a store that Storage Usage's "Clear cache" empties; upstream's grid runs unpaced with the iCloud lane on (`MediaGridPhotoLibraryServices.applyAppPacing`, `ThumbnailFillPacing`).
- Request de-duplication (2026-11-08, shared core): `photos.getUserPhotos` / chat-photo `messages.search` for the avatar gallery are shared between concurrent callers, kept 60 s (dropped at once when the peer's photo changes or the account edits a profile photo) and paused after a FLOOD_WAIT; the profile photo signal no longer restarts on presence/typing peer-view updates. Upstream sends one request per peer-view emission. Generic helper: `RequestCoalescer` (TelegramCore/Sources/Utils).
- Poll results (2026-11-08, shared core): an unchanged open poll that re-enters a chat view within 60 s of its last `getPollResults` is not fetched again at once (upstream fetches on every entry). The 30 s refresh while a poll stays visible and user actions (vote, voters list) are unchanged.
- Wallet requests (2026-11-08, Nanogram wallet, shared core): the automatic TON Connect session refresh on foreground runs at most every 5 minutes unless a wallet screen is open; a `WALLET_UNAVAILABLE` answer is remembered across launches for 5 minutes (a visible wallet screen asks at once). Upstream 13.2 has the wallet (`submodules/WalletContext`, `TelegramEngine/Wallet`); the throttle, the remembered `WALLET_UNAVAILABLE` (`WalletRequestMemory.swift`), the `WalletGetStateError` cases and `WalletStateRetryPolicy` are ours.
- Wallet compiled off in the iOS store build (2026-12-01, App Review 5.6): upstream shows the wallet when the server sends `wallet_available`. Here `WalletConfiguration.isAvailable` is `buildOffersWallet && wallet_available`, and `buildOffersWallet` is true only under `NANOGRAM_WALLET_ENABLED` (defined nowhere, like `NANOGRAM_PURCHASES_ENABLED`) or on macOS (the Mac's SwiftPM package cannot see the app's conditions; its Mac App Store edition must gate the wallet in the Mac app). The Settings > Wallet row and every iOS gate that reads `isAvailable` stay hidden; `Telegram/BUILD` claims no `ton`, `tonsite` or `tc` URL schemes; `walletFakesTransfers` (the dev-account fake balance) is DEBUG-only. Upstream's wallet-balance chip on another user's profile reads it too (`PeerInfoHeaderNode`, and since 13.5 profile v2's `ProfileSnapshotAdapter`). Gifts (13.5, 68be28f5f): the new on-chain sale and offer flows read the wallet through `giftWalletContext(context)` (`GiftViewOnchainSale.swift`, nil unless `buildOffersWallet`), so the store build takes upstream's own no-wallet paths (no on-chain buy, which would ask the server to create a wallet; no listing, offers or wallet moves; Grams total is earnings only); "Open Wallet", "Top Up" and the moved-to-wallet "View" are build-gated, the wallet-required alert says "Fragment listings are unavailable right now.", `makeGiftGramsBalanceScreen` opens the account's TON history without the wallet, and `presentGiftTonBalanceNeeded` (`GiftViewBuyGift.swift`) shows upstream's insufficient-Grams alert only with the wallet, else the balance-needed screen. Not done: `AccountContextImpl` still creates a `WalletContext` for every account in the store build (making it optional needs every `makeWallet*Screen` caller gated first). Sync: route new `context.walletContext` reads in Gifts through `giftWalletContext`. Tests: `//submodules/WalletContext:WalletConfigurationTests`.

### Chat features
- Round video transcription collapse (upstream bug fix, 2026-11-07): a collapse during the 0.2 s expand animation no longer leaves the
  round video hidden; `InstantVideoFileTransitionGate` in `ChatMessageInteractiveInstantVideoNode` drops the stale expand completion.
  Sync: keep the token in `animateTo`'s completion and the `begin()` in `animateFrom` if upstream changes these methods.
- Gift store and gift transfer list: loading the next page from the scroll callback is dispatched to the next main-queue turn (`Queue.mainQueue().justDispatch`, upstream's own idiom in the craft and profile gift lists). Upstream calls it inline, and a scroll event during the screen's layout re-entered the update and crashed (TestFlight 202611061452). Where: `Gifts/GiftStoreScreen/Sources/GiftStoreScreen.swift`, `Gifts/GiftOptionsScreen/Sources/GiftOptionsScreen.swift`. On an upstream merge keep the dispatch.
- What: News feed, opening a channel at a post, suspicious-peer chat gate, Postbox to TelegramEngine refactor. CoreList is upstream's chat history backend (the default for the rotated chat since 13.1.1); ours: the Debug "Chat: old list (ListViewImpl)" opt-out `forceListViewImplChatBackend` (replaces upstream's force-on `coreListChatBackend`), the server killswitch `ios_killswitch_disable_corelist_chat_backend` (upstream dropped it in 13.5; both exempt upstream's `forcesCoreListBackend` lists, the Saved and Polls profile tabs, which need CoreList for the tab's scroll chain; c0feab482, `docs/chat/corelist-chat-history-backend.md` item 4), ChatRowPrep, row retirement and the viewport invariant. Date and topic header pills keep our scroll-activity debounce (`ScrollActivityDebounce`) on top of 13.5's stacked-header delay (`CoreListChatHistoryHeaders.swift`).
- Also: always-on numbers-only diagnostics for an empty history viewport (`CoreListInvariant` log tag; `CoreList/CoreListDemo/ViewportInvariant.swift`, `CoreVirtualListView.checkViewportInvariant`, `docs/chat/corelist-chat-history-backend.md` "Empty-viewport diagnostics"). Logging only, no behaviour change.
- Where: docs/subsystems/channel-post-and-news-feed.md, docs/subsystems/suspicious-peer.md, docs/chat/.
- Context-menu reaction with the keyboard up lands through the chat's standalone animation (menu in the keyboard window cannot show the flight). Where: `ContextReactionLandingRoute.swift`, `ChatContextReactionStandaloneLanding.swift`. Upstream: no.

### Platforms
- What: iPad (resizable chat list, window controls, Split View cameras), iPhone Duo reserved corners, iOS 26/27 window and touch handling, standalone Apple Watch client.
- Where: docs/iphone-duo-layout.md, docs/ios27-windows-and-touches.md, `Telegram/WatchApp`.
- iPad floating keyboard in a floating window: upstream reserves the floating keyboard's height inside a Slide Over / windowed app (input panel lifted, empty area below);
  ours reserves height only for a docked keyboard that overlaps the window. Where: `TabletLayoutRules.swift` (`tabletWindowedKeyboardHeight`), `WindowContent.swift` keyboard handler. Since 13.5 combined with upstream's #219 keyboard rules: an empty end frame on a tablet means nothing is docked, a hide clears the height, and an empty frame no longer clears it when the window has no input height (upstream's). Needs a device check (hardware, floating and Stage Manager keyboards).
- iPad display link: upstream always runs the shared display link at up to 120 Hz on an iPad; ours asks only for the rate the active
  animations need, as on the iPhone (always; its Debug Settings switch was removed on 2026-11-08). Where:
  `TabletEnergyRules.swift` (`sharedDisplayLinkFrameRateRange`), `SharedDisplayLinkDriver` (`DisplayLinkAnimator.swift`).
- libopus builds from the xiph/opus v1.6.1 submodule (`third-party/opus/opus`, 22244de5) with CMake + Ninja, no tarball; libwebp uses Ninja (2026-11-14). The options live in nanogram-deps (`shared/opus/opus-options.sh`, shared by iOS, Mac and later Android; OSCE speech enhancement compiled in behind the opt-in "Enhance voice messages" switch, models pinned in `MODULE.bazel`), with `OPUS_PRESUME_NEON=ON` so the Mac keeps NEON; the Mac moved from fixed point to floating point (CHANGELOG.md). Where: `third-party/opus`, `third-party/webp`. Upstream: no (upstream vendors the tarball and runs configure; 13.5 builds it with `--enable-dred` and `USE_WEIGHTS_FILE`, which we do not). The 1.6.1 release tarball is only test input for `//third-party/opus:opus_dnn_weights`; upstream 13.5 commits it (10 MB), we pin it as `http_file @opus_release_tar_gz` in MODULE.bazel (xiph URL plus osuosl mirror, sha256 6ffcb593; 638be2918). Sync: keep ours; delete the tarball again if a merge re-adds it (`catalyst-build/native-scripts/opus.sh` still names it).

### Branding and identity
- What: Nanogram name, icons (Sphere default), bundle names, Siri phrases, language packs; a lint keeps Telegram's name and logo out. Own bundle identifiers and team.
- Where: `tools/dev/lint/branding.py`, `Telegram/Telegram-iOS/Nanogram.icon`.
- Also: the app bundle and executable are `Nanogram.app` / `Nanogram` (`Telegram/BUILD` `bundle_name`, 2026-11-08); the Bazel target and `Telegram.ipa` keep upstream's name.
- Upstream: no.
- Also: intro tour (2026-12-01, App Review 5.6 and Telegram API Terms 2.2): `Tour.Text1` says "An **unofficial** app for the Telegram network"; upstream's "world's fastest" and "faster than any other application" claims are gone (Text2: tuned for speed and low battery use); Text6 credits the free Telegram cloud. Only `en.lproj/Localizable.strings` (RMIntroViewController reads it from the bundle). `Calls.RatingTitle` joined `NanogramIdentityKeys`.
- Also: own URL scheme `nanogram://` (2026-11-15, owner request: launchers such as one sec open Nanogram even when official Telegram, which also claims `tg://`, is installed). `Telegram/BUILD` registers it as a third URL type; `NanogramAppScheme` (NanogramFeatures) makes `AppDelegate.openUrl` treat a bare `nanogram://` as "bring the app up" and `nanogram://x` as `tg://x`, so the scheme is never handed back to iOS (which would reopen the app).

### Call switch defaults (iOS)
- What: livestream hardware decoding, native camera frames, system noise suppression, the thermal video ladder and group
  noise = RNNoise only are on by default and stay switchable (system noise suppression, group noise, the thermal ladder and
  advanced ducking in Settings > Nanogram Features; livestream hardware decoding and native camera frames in Debug Settings >
  Streams & Calls); each has a new storage key so earlier saved
  values do not count. Since 13.5 livestream hardware decoding does nothing: upstream moved livestream playback out of tgcalls into the app (`GroupCallStreamPlayer`), and the switch's hook went with the old player (remove or rewire it: owner decision). Advanced ducking (other apps' audio may reach the peer; unchecked on a call), the reference engine, VoIP TCP
  and on-device translation stay off.
- Why: owner decision, 2026-11-06 (measured wins, local only, nothing on the wire).
- Where: `submodules/TelegramUIPreferences/Sources/ExperimentalUISettings.swift`, `docs/subsystems/tgcalls/call-switches-and-review-fixes.md`.
- Upstream: no (the switches are ours).

### Call controls (iOS)
- What: route requests are skipped only when the session reports that route; CallKit mute uses `callUUID`, is reported back
  from the app (its own echo ignored), reaches the conference after a 1:1 upgrade, and the loudspeaker is put back after a
  reactivation while the route is the phone's own; camera facing follows the capturer; the 1:1 camera preview releases the
  camera on any dismissal that is not a share; short-log lines for route requests.
- Why: iPhone 14 speaker report and the controls audit (2026-11-06).
- Where: `submodules/TelegramCallsUI/Sources/{AudioOutputRequestPolicy,CallKitActionTarget,CallKitMuteSync,CameraFacingTracker,CallKitIntegration,PresentationCall,PresentationCallManager,PresentationGroupCall,SharedCallAudioContext}.swift`, `submodules/TelegramAudio/Sources/{ManagedAudioSession,AudioRouteClassification}.swift`.
- Upstream: all of these are upstream code paths (`setCurrentAudioOutput`, `action.uuid`, `setCallMutedImpl`, `useFrontCamera`); expect conflicts there on import.
- Sync: re-check the three guards when `PresentationCall.swift` / `SharedCallAudioContext.swift` change upstream.

### Liquid Glass usage (iOS)
- What: the floating chat history buttons share one `GlassBackgroundContainerView` and their badge is a tinted fill, not
  glass on glass; the history button keeps `isInteractive` after a theme update; `GlassBackgroundContainerView.update`
  applies size and style only when changed; the custom parts of glass (legacy fill and rim before iOS 26, custom blur
  radius in the context menu and QR Studio) follow Reduce Transparency and Increase Contrast live (`GlassEnvironment`).
- Why: Apple's Liquid Glass guidance (group glass in a container, no glass on glass, honour accessibility settings) and the
  iOS chat-scroll GPU traces of 2026-11-06 (~5 "Read Surface" passes per frame).
- Where: `submodules/TelegramUI/Sources/{ChatHistoryNavigationButtons,ChatHistoryNavigationButtonNode}.swift`,
  `submodules/TelegramUI/Components/GlassBackgroundComponent/Sources/{GlassBackgroundComponent,GlassEnvironment,GlassStackHostGeometry,GlassContainerUpdateGate,GlassMemberVisibility}.swift`.
- Upstream: `ChatHistoryNavigationButton*` and `GlassBackgroundComponent.swift` are upstream files (the container, the view init and `update` changed in a few places); the rest is new.
- Also: a hidden floating button gives up its glass (`GlassBackgroundView.update(isVisible: false)`, state in `GlassMemberVisibility`), because the shared container draws a member that is only faded or scaled down (a visible dot that merged with the visible button).
- Sync: re-apply the container hosting if upstream changes how `ChatHistoryNavigationButtons` adds its buttons.
- Not done: replacing Telegram's navigation bar, tab bar or edge effect with system ones, and the iOS 26 luma clamp, are owner decisions.

### Chat-scroll, chat-open and emoji-panel behaviours (iOS, always on since 2026-11-08)
- Default: owner decision 2026-11-07 after using them on device, then the Debug Settings switches were removed on 2026-11-08 (measured on device: ours won or tied): prepare layout ahead, reuse row views, defer non-visible chat-open setup and the emoji panel deferral (first-responder handoff and heavy GIF layers) are now always on. `ExperimentalUISettings.chatScrollExperiments`, `chatOpenDeferSetup` and `emojiPanelDefersHeavyWork` and `ChatScrollExperiments` / `EmojiPanelOpenTuning.setDefersHeavyWork` no longer exist.
- What: "prepare layout ahead" builds the rows just beyond the loaded
  edge of the CoreList chat on a background queue and uses a result only for an exactly equal key. "Reuse row views"
  tears unloaded rows down at an idle run-loop turn and pools the sticker row view.
- Why: the owner's chat-scroll traces of 2026-11-06 (row build 29 % of main during scroll, text layout ~220 ms, row teardown 76 ms).
- Where: new module `submodules/TelegramUI/Components/Chat/ChatRowPrep`; `CoreListChatRowPrefetcher.swift` and
  `CoreListChatHistoryBackend.swift`; `CoreVirtualListView.rowRetirementHandler` / `releaseRetiredRow` / `currentContentWidth`;
  `ChatMessageItemView.supportsRowReuse` / `prepareForRowReuse` (sticker row overrides them);
  `ChatMessageItemImpl.resolvedItemViewClass()` (the former inline class choice); `ChatControllerInteraction.rowPrepEpoch`
  (`didSet` on the properties a row's layout reads); `DebugController.swift` (switch rows removed).
  Also `Display/TransformImageNode.resetArguments()` (new, used by the pooled sticker row) and `ChatMessageStickerItemNode` (placeholder removal by node, new `dateAndStatusNode` on reset).
- Upstream: `ChatMessageItemImpl`, `ChatMessageItemView`, `ChatMessageStickerItemNode` (the `firstTime` closure variable became a
  member) and `ChatControllerInteraction` are upstream files with small changes; the rest is new. Not shared with the Mac (CoreList is iOS only).
- Sync: a property added upstream to `ChatControllerInteraction` that a row's layout reads needs the `rowPrepEpoch` `didSet`; a
  property added to `ChatMessageStickerItemNode` needs a ledger entry and a reset in `prepareForRowReuse` (the ledger test fails otherwise).
### List scroll: display link rate, deferred accessibility (iOS, no switch since 2026-11-08)
- What: the shared display link asks only for the rate its animations need (60 Hz, or 30 Hz when every link asks for 30 or less) instead of upstream 13.2's rule (`.default` for links of 60 fps or less, so up to 120 Hz on ProMotion). `ListViewDeferredAccessibility` builds row accessibility strings after rows stop arriving (immediately only while VoiceOver or Switch Control runs) instead of inside each row's layout, as upstream does.
- Why: the owner found chat-list scrolling short of 120 Hz (2026-11-07). A code comparison against 13.2 found the list engine
  identical and these two of our changes as the only ones on the scroll path; the Debug Settings A/B switches (display link rate, accessibility timing, a per-scroll pacing log) were run on device, our variant won or tied, and the switches and the pacing log (`ListViewScrollPacing`) were removed on 2026-11-08. Our variant is the only one now.
- Where: `TabletEnergyRules.swift` (`sharedDisplayLinkFrameRateRange`), `SharedDisplayLinkDriver`, `ListViewDeferredAccessibility`. Not shared with the Mac.
- Upstream: differs (as above); the upstream rule function was deleted.

### Chat list rows (iOS, always on since 2026-11-08)
- What: lazy rare subnodes (always on; the Debug Settings switch was removed 2026-11-08). A `ChatListItemNode` adds its rarely shown parts (community shadow, status, pinned / hidden-peer / muted icons, badge, mention badge, online dot) to its node hierarchy only when the row first shows them, at the same z-position as in `init`. Pixels and animations are identical.
- Why: the owner's iPhone misses frames at 120 Hz when rows enter; a CPU profile showed the row's whole subnode tree materializing views/layers on the main thread at its first `.layer` touch, and the Core Animation commit growing with layers per row (commit 1ab7a640).
- Where: `ChatListLazySubnodes.swift` (pure placement), `ChatListItem.swift` (`ChatListItemNode.init`, `showLazySubnode`, `updateLazyFrame`/`updateLazyAlpha`, `subnodeLedger`, call sites in the apply closure and `setupItem`), Not shared with the Mac.
- Upstream: differs (upstream adds every subnode in `init`).
- Sync: a child added to `ChatListItemNode.init` needs a `subnodeLedger` decision (the test fails otherwise). A new `transition.update*` or `.layer` touch of a lazy node must use the lazy helpers or follow `showLazySubnode`. Any new `avatarNode` overlay needs the `showLazySubnode(.onlineDot)` gate before it. Keep every plain write on lazy nodes.

- What (back swipe preparation): the screen beneath the top one is prepared (always on; on by default since 2026-11-08, the Debug Settings switch "Back swipe: prepare the previous screen", id 148, its setting `backSwipePreparePreviousScreen` and the `backPrep=` hitch label were removed on 2026-12-01; a stored `backSwipePreparePreviousScreenDefaultOn` key is ignored). While a screen is idle (0.6 s after it settled), the screen beneath it in the stack is laid out and drawn off the hierarchy, so the edge swipe's start inserts a ready node instead of laying it out and waiting for its drawing. One level only, freed on a memory warning. Why: a 3 ms-sampled trace showed ~70 ms in `interactivePopBegan` per swipe start. Where: Display `NavigationContainer.swift` (`schedulePopPreparation`, `preparePopController`, `bottomControllerLayout`), `NavigationPopPreparation.swift`. iOS only (Display is not in `docs/mac-core-paths.txt`).

- What (async media previews): always on (the Debug Settings switch was removed 2026-11-08). While the user scrolls the chat list, a bulk insert (more than 3 rows, e.g. paging in more chats) no longer asks its rows to decode their media previews on the main thread (`ChatListSynchronousLoadingPolicy`, `userIsScrolling`); a preview may show a placeholder for a frame. First content, folder switch and jump to top stay synchronous. Differs from upstream. Why: a 3 ms-sampled stall showed ~40 ms of `mediaGridMessagePhoto` decoding for one row on the main thread. Not shared with the Mac. Incremental chat-list updates (not the first load, a folder switch, a jump or a bulk change) also load avatars and previews asynchronously (`ChatListSynchronousLoadingPolicy`, ad25f6c86); upstream sets `PreferSynchronousResourceLoading` for every non-animated insert.

- What (row reuse): always on (the Debug Settings switch, off by default, was removed 2026-11-08). Up to 8 ordinary chat rows that left a main chat list, folder or the archive list are reset and reused for the next rows of that list instead of building new nodes. Plain rows only; swiped, highlighted, typing, animating, forum, community, edit and context-menu rows are destroyed as before.
- Why (row reuse): building a `ChatListItemNode` costs more than the 120 Hz frame budget; reuse removes that cost from the scroll path. The owner measured it on a device.
- Where (row reuse): Display `ListRowPool.swift`, `ListView.swift` (`itemNodeRemovedObserver`, `containsItemNode`, `ListViewItemNodeRemovalPolicy`), `ListViewItemNode.swift` (`prepareForPoolReuse`, `poolResetLedger`), `ImageNode.swift` (`prepareForReuse`, `reuseLedger`); `AvatarNode.swift` (`prepareForReuse`, ledgers); `PeerPresenceStatusManager.cancel()`; ChatListUI `ChatListRowReuse.swift` (facts, refusals), `ChatListItem.swift` (`rowReuseRefusal`, `prepareForRowReuse`, ledgers, `nodeConfiguredForParams` split into `configureNewNode` / `configureReusedNode`), `ChatListNode.swift` (pool, observer, drain triggers); Not shared with the Mac.
- Upstream (row reuse): differs (upstream builds a new node for every row).
- Sync (row reuse): any stored property added to `ChatListItemNode`, `ItemListRevealOptionsItemNode`, `ListViewItemNode`, `AvatarNode` / `ContentNode` or `ImageNode` needs a reuse-ledger decision (the Mirror tests fail otherwise). A new optional child or view added by the apply must be removed in `prepareForRowReuse` or refused in `rowReuseRefusal`.

### Chat list cost (iOS, 2026-12-02)
- What: ChatListUI builds the folder tags' predicates once per mapping (`ChatListItemTagFolders`; upstream builds them per row and folder); the old screen's stories and archive tooltip notice reads take one answer (upstream leaves the live view open; the archive read could push the archive twice); a chat list row's typing dots animate only while the row is seen, in the lists that report their rows' visibility (`ChatListNodeInteraction.reportsRowVisibility`, set by `ChatListNode` and chat list v2; off by default, so the Settings previews' rows, laid out outside a list, keep their dots running). Additive APIs, off by default: CoreList's `reportsVisibleRows`, ChatTitleActivityNode's `isAnimationSuspended`. Chat list v2 (ours) uses them: neighbour folder pages' rows are not visible, the header follows only editing and the selection, updates that change no row are dropped on the page's queue (`ChatListV2RepeatFilter`), skipped passes do not run the pinned tint's link (they set it once with their transition, so a folder switch still animates it).
- Why: main-thread turns, wake-ups and leaked account-manager views on the chat list (owner's device logs, build 202612021030: about 32 wake-ups a second in the foreground and heap growth; see CHANGELOG.md Unreleased).
- Where: `ChatListNode.swift`, `ChatListNodeLocation.swift`, `ChatListController.swift`, `ChatListTypingNode.swift`, `ChatListItem.swift` (ChatListUI); `CoreVirtualListView.swift`; `ChatTitleActivityContentNode.swift`, `ChatTitleActivityNode.swift`; ChatListV2Model/ListHost/Screen. Commits 351817056, ad6d69cbe, 35217b377, 5a60dde85, e16615bb9, d42796009, 162d9328a, 74e8e4bdf. Not shared with the Mac.
- Upstream: yes for the tag predicates, the notice reads and the typing dots (plain fixes); the CoreList property could go with them.
- Sync: `chatListItemTags` takes `tagFolders`; keep the shared `ChatListItemTagFolders` in `mappedInsertEntries`/`mappedUpdateEntries` when upstream changes them (`ChatListItemTagsTests`). A new live notice read in the chat list takes `take(1)`. `ChatTitleActivityIndicatorNode.didEnterHierarchy` must keep checking `isAnimationSuspended`. A new list of `ChatListItem`s sets `reportsRowVisibility` only if it reports `visibility` to its rows; `ChatListItemNode.setupItem` must keep setting the suspension before the apply.

### Performance, battery and log-volume fixes (iOS, 2026-11-11)
- What: back-swipe hitch windows close at the end of the swipe; the covered screen is redrawn at idle when its rows changed; unchanged chat rows keep their `stableVersion` on `allUpdated` updates (R20); only viewport rows decode photos synchronously at chat open; the delete dust snapshot is drawn at scale 1.0 and skipped above 900 pt; fling flights do not pin the sampling link to 120 Hz and do not pin the rate in Low Power Mode; chat-list media previews skip an unchanged layout; the send tap commits the keyboard autocorrection only when something is pending; "Network protocol dumps" is its own Debug Settings switch (off by default), MTContext dumps are skipped in app extensions, frame-hitch stacks are one per window; `account.getChatThemes` is not repeated for the same hash within 10 minutes.
- Why: owner's traces and the 1 GB/day write-limit reports; see CHANGELOG.md `Unreleased` for each finding.
- Where: `Display` (`NavigationHitchWindow`, `NavigationPopPreparation`, `Keyboard.swift`, `FrameHitchMonitor`), `ChatRowPrep` (`ChatRowStableVersion`, `ChatViewportLoadBudget`, `ChatDustSnapshotPolicy`), `CoreListChatHistoryBackend`, `PhysicsScrollEngine`, `ChatListMediaPreviewLayoutGate`, `DebugController`.
- Upstream: differs. Shared with the Mac (`docs/mac-core-paths.txt`): `MtProtoKit` (`MTLogging`, `MTContext.m` guards; `MTLogEnabledValue` now starts false), `TelegramCore` (`Log.swift` `logNetworkDumps`, `LoggingSettings`, `ChatThemes.swift` request gate). Everything else is iOS only.
- Sync: a new MtProtoKit dump belongs behind `MTLogEnabled()`, or `MTLogContextDumpEnabled()` when an extension loads it; a new MT line that must stay with the switch off uses `MTShortLog`.

### Notification filtering entitlement and the incoming call fallback (iOS)
- What: the Notification Service extension is signed with `com.apple.developer.usernotifications.filtering` (Apple
  granted it for the `.NotificationService` App ID on 2026-11-30). As upstream, it hands a call push to CallKit
  (`CXProvider.reportNewIncomingVoIPPushPayload`) when system integration is on and silences pushes with nothing to
  show (service pushes, a call CallKit took, a call already over or already ringing) with empty content. Kept on top of
  upstream for the cases CallKit does not ring: with system integration off, or when CallKit could not take the call
  (`ringsAfterCallKitError`: unknown, unentitled, or an error outside CallKit's incoming-call domain; block list and Do Not Disturb stand), the call rings
  as a notification with the ringtone, Time Sensitive, the caller hidden while locked or when names are hidden on the
  lock screen, localized text, Answer/Decline, and an acknowledgement so the caller sees "Ringing"; after delivery the
  extension keeps asking `phone.receivedCall` every 2 s for the ringtone's 30 s (`IncomingCallRingWatch`; a decline or
  answer on another device sends no push) and takes the ring down when the call is over; a missed-call push or the
  call's service message (for calls the server reports over), the app when it rings or the call ends, and the 90 s
  sweep take it down too. A repeated push of the same call never rings twice, also after a CallKit refusal. Upstream then shows a silent banner that names the caller even while locked
  and is never taken down, and loses a call CallKit refused.
- Removed (they only existed without the entitlement): the Info.plist switch `NanogramNotificationFiltering`, the quiet
  placeholder for service pushes (and the app's sweep of placeholders and of the server's raw alerts, as upstream), the
  passive copy of a quieted call (now empty content), and the ring marker on the empty content of a call CallKit takes.
- Why: Apple's documented way to silence a push and to report a call from the extension; the fallback fixes upstream's
  problems on the paths CallKit does not cover.
- Where: `Telegram/BUILD` (`notification_service_filtering_bundle_ids`: the extension only; the main app keeps
  upstream's official-only rule because Apple did not grant Nanogram's main App ID), `tools/dev/device_signing.py`,
  `tools/dev/tg` (profile checks), `Telegram/NotificationService/Sources/IncomingCallPushPresentation.swift`,
  `IncomingCallRingWatch.swift`, `IncomingCallCommunication.swift` (the ring is drawn from an `INStartCallIntent`: caller photo,
  and needed for `defaultRingtone`), `ExtensionRequestCompletion.swift`, `NotificationService.swift`,
  `NotificationServiceOutcome.swift`; `submodules/NotificationsPresentationData` (`IncomingCallNotifications`,
  `IncomingCallNotificationRouting`, `IncomingCallResponse`); `submodules/TelegramCore/.../ProbeIncomingCall.swift`
  (acknowledgement and missed-push check); `AppDelegate.removeStaleCallNotifications`.
- Upstream: same for CallKit and empty content; differs in the fallback ring above and in signing the main app with the
  key (official bundle only). Shared with the Mac: only `ProbeIncomingCall.swift` in `TelegramCore`, unchanged here and
  unused by the Mac.
- Sync: keep upstream's `.call`/`.groupCall` branches as they are and our fallback inside
  `IncomingCallPushPresentation.present`; the watch starts only on its ring branch (`startWatch`), never with CallKit;
  empty content must stay empty (no userInfo marker) so iOS drops it.

### Notification tone "None" still vibrates (iOS)
- What: with a chat's or category's tone set to None, a message push gets the bundled near-silent `nanogram-none-haptic.caf` as its sound, so iOS fires the Taptic Engine (per Settings, Sounds & Haptics). Upstream shows no sound and no vibration. Only when our own settings resolve to None and notifications are on; muted chats, "Send without sound", reactions, stories, calls and pushes that already carry a sound are unchanged.
- Why: iOS vibrates only for a notification that has a sound, and the server omits `sound` for None.
- Where: `Telegram/NotificationService/Sources/NoneToneHaptic.swift`, `NotificationService.swift` (`processAction`, lookup before the action switch), `Telegram/Telegram-iOS/Resources/notifications/nanogram-none-haptic.caf`; tests `Telegram/NotificationService/Tests/NoneToneHapticTests.swift`. iOS only.
- Upstream: no (could be offered). Nothing changes what is sent to the server.
- Sync: the action block in `NotificationService.swift` is wrapped in a closure without re-indenting; on a conflict keep upstream's block and re-wrap it.

### Chat camera hand-off enables the preview and starts the camera (iOS)
- What: tapping the attach-menu camera tile turns the shared preview back on and starts the camera unless the tile itself had started it, before the full-screen camera takes both; upstream left the preview off when Power Saving had disabled the tile's live preview, and left the camera stopped when the tile was tapped before it first came on screen (frozen picture in both cases).
- Where: `submodules/TelegramUI/Components/ChatMediaSend/Sources/MediaPickerCameraCell.swift` (`mediaPickerChatCameraHandOff`), `submodules/MediaPickerUI/Sources/MediaPickerScreen.swift` (`cameraTapped`).
- Upstream: no (upstream bug, 13.2).

### Attach menu performance and battery (iOS)
- What: the chat camera tile creates its camera on the first start or tap; the thumbnail filler pauses while the picker is covered (editor, camera, minimized); the editor reads a caption saved on focus loss without keyboard autocorrection (`captionWithoutAutocorrection`, optional on `TGCaptionPanelView`) and the covered picker defers its selection relayout; the shared MediaGrid store, launch images and filler index are released after the last picker; the whole-library catalog pass runs at utility QoS after the first 4,096 items; the album list is built when the albums menu opens; `TGMediaEditingContext` opens its disk cache and creates directories lazily; `[FrameHitch]` windows attachGridScroll, attachGridZoom, attachEditor, camera.
- Where: `submodules/MediaPickerUI/Sources/` (`MediaPickerScreen.swift`, `MediaPickerMediaGridHost.swift`), `submodules/TelegramUI/Components/{ChatMediaSend,MediaGridPhotoLibrary,MediaGrid,ChatMediaEditorScreen,LegacyMessageInputPanel,CameraScreen}`, `submodules/LegacyComponents/Sources/TGMediaEditingContext.m`, `TGPhotoPaintStickersContext.h`.
- The thumbnail fling gate and prefetch (`ThumbnailScrollGate`, aff2251e2, 2d6144ab4) apply only to the legacy grid (`mediaGridLegacy` or the server kill switch); MediaGrid V2 is the default.
- Upstream: no. Details: CHANGELOG.md, Unreleased.
- Sync: expect conflicts in `MediaPickerScreen.swift` (camera creation, groups, `hasGallery`) and `TGMediaEditingContext.m`; keep upstream's logic and re-apply the lazy creation.

### Shared native libraries come from one source (W1.1, iOS)
- What: libraries that Android also builds are submodules of the same upstream or klaipher fork at the same commit instead of vendored copies (proofs: docs/shared/w1-1-identity-proofs.md). Mac gets them through the core pin. The commits below are the ones of the move; the current pins are in `shared/shared-libraries.json` (`tools/dev/native/check_shared.py` compares them with the gitlinks).
- Upstream: no (layout only; sources are byte-identical to the old copies except where listed).
- FFmpeg: `submodules/ffmpeg/Sources/FFMpeg/ffmpeg-9.0.2` = klaipher/FFmpeg `nanogram` d84c50bc (also Android's). Only source differences from the old copy: Android's `libavcodec/hevc/hevcdec.c` and `libavutil/encryption_info.c` fixes.
- boost_regex: `third-party/boost_regex/regex` = boostorg/regex boost-1.92.0 (7760ef2a); headers byte-identical to the old vendored copy.
- WAMR: `third-party/wamr/wamr` = bytecodealliance/wasm-micro-runtime WAMR-2.4.5 (25bd7eb6). Sources byte-identical to the old vendored subset; the BUILD compiles the same files.
- ogg: `third-party/ogg/ogg` = xiph/ogg v1.3.6 (be05b13e); the generated `config_types.h` is the only local file (`third-party/ogg/overlay/ogg/`).
- opusfile: `third-party/opusfile/opusfile` = xiph/opusfile v0.12 (a55c164e). The old copy's only local edits were three include paths, replaced by BUILD `include_prefix` and `//third-party/opus:opus_flat_headers`. The second in-tree copy under `submodules/OpusBinding/Sources/opusfile` was deleted in stage 2.
- libwebp: `third-party/webp/libwebp` = webmproject/libwebp v1.6.0 (4fa21912); old vendored copy byte-identical except CRLF in `gradlew.bat`.
- td: `TdBinding/SharedHeaders` (a copy of td headers) is gone; `TdBinding/Package.swift` reads the `td-headers/` symlinks into the `third-party/td/td` submodule.
- boringssl: superseded by stage 2 (the klaipher/boringssl fork submodule).

### Shared native libraries, stage 2: forks and submodule swaps (W2.I1, iOS)
- What: libraries that carry Nanogram changes now come from ONE klaipher fork branch (or one official pin) that Mac and Android pin as well; the vendored copies are gone (proofs: docs/shared/w2-i1-identity-proofs.md). Mac gets them through the core pin. The commits below are the ones of the move; the current pins are in `shared/shared-libraries.json`.
- Upstream: no (layout only; sources are byte-identical to the old copies except where listed).
- shared/: submodule `shared/` = klaipher/nanogram-deps (private, `main`; pin moves with each manifest change) holds the manifest `shared-libraries.json`, `check_shared.py`, `parity.py` (now knows `pin ... android=` and the `lib` directive), the cache policy, `feature-parity.md` and `development-pipeline.md`. `tools/dev/parity/parity.py` and `tools/dev/native/check_shared.py` are thin wrappers; the tglint pre-push hook runs `check_shared.py --side ios`. `tools/dev/cachegc/cache-policy.json`, `docs/feature-parity.md` and `docs/development-pipeline.md` are deleted here (read `shared/...`); the parity `mirror` line for feature-parity.md is gone.
- OpusBinding: its second, older in-tree copies of opusfile (an old pre-0.12 snapshot) and ogg (1.3.2 era) under `submodules/OpusBinding/Sources/{opusfile,ogg}` are deleted; the module depends on `//third-party/opusfile` (v0.12) and `//third-party/ogg` (v1.3.6), the single sources. The old copies had no Nanogram edits beyond include paths (`"opusfile/opusfile.h"`, `<opus/opus_multistream.h>`), which `include_prefix` and `opus_flat_headers` now provide. Package.swift (Mac) reads them through symlinks in `SwiftPMLinks/`. Behaviour change: current opusfile bug fixes (e.g. 32-bit read overflow checks).
- native-libs.json: probes for ogg, opusfile, boost-regex and WAMR (version read from the submodule files or the BUILD comment), on both sides (the Mac reads them through `submodules/telegram-ios/`).
- libprisma: BUILD compiles with `-DBOOST_REGEX_MAX_BLOCKS=1536` (the library and its host test), the value Android already uses; it bounds boost regex's recursion memory so a hostile code block cannot exhaust it.
- openh264: `third-party/openh264/openh264` = klaipher/openh264 `nanogram` 3583f617 (v2.7.0 + levels 6.0-6.2 + subcodec sprite mode). All 432 files of the old vendored copy are byte-identical to the fork tree. BUILD paths are `openh264/...`; the public headers keep the include path `third_party/openh264/src/codec/api/wels/` (`include_prefix`). Subcodec's symlink, CMake and CLAUDE.md point at the submodule.
- rnnoise: `third-party/rnnoise/rnnoise` = klaipher/rnnoise `nanogram` d2d79970 (xiph v0.2 + portability headers, denoise.c hardening, trimmed model). `cmp` shows all 29 source files, `rnnoise.h` and COPYING of the old copy identical to the fork. BUILD globs `rnnoise/src` (minus the three tools with `main`), header `rnnoise/include/rnnoise.h`, same 3 symbol renames.
- libprisma: `third-party/libprisma/libprisma` = klaipher/libprisma `nanogram` c061944d. The core (`libprisma/`), the grammar data and ONE `apple/Syntaxer` (iOS and macOS, replaces both copies) come from the fork; the BUILD maps `libprisma/Syntaxer.h` with `include_prefix`, bundles the fork's grammars.dat (byte-identical to the old Resources file) and keeps `SyntaxHighlighterRecursionTests` in this repo. New in the fork: Android's per-move regex budget, weak tree pointers, `searchesToGiveUp` (both budgets kept), so highlighting hostile code blocks is bounded in time as well as depth.
- SQLCipher: `submodules/sqlcipher/amalgamation` = klaipher/sqlcipher-amalgamation `nanogram` 9948d5af (tag v4.20.0-nanogram1, SQLCipher 4.20.0 / SQLite 3.54.1). `sqlite3.c` and the three headers are byte-identical to the old vendored files; BUILD and Package.swift keep all defines and the `<sqlcipher/sqlite3.h>` include path. Android takes the same amalgamation (codec on against BoringSSL, no key).
- Unneeded-code cleanup (2026-11-15): two branded RMIntro PNGs that were never bundled are back to upstream (shipped copies are in `Resources/intro`), and the twidget Cocoa shim is gone (the fork guards its imports). Both remove sync conflicts and diffs.
- QuickJS: `third-party/quickjs-ng/quickjs` = klaipher/quickjs `nanogram` f6fc68b9 (TelegramMessenger/quickjs b526a817 + the widget runtime's host API: auto-init properties, class prototypes on first use, string access, host-class global, host time and randomness, memory-limit hook, `JS_SetStopped`, dumps only on request). One engine for iOS, macOS and Android. The shim, `BUILD` and the C tests stay here; `JSInterruptHandler` now takes the `JSContext*`. VENDOR.md is a pointer to the fork's NANOGRAM-CHANGES.md. 13.5 (5c5b5d89): the fork carries 13.5's change 13 (91c6bb0: `js_parse_class` fails the parse on a recorded allocation failure instead of writing 4 bytes past the buffer) and does change 10 (`JS_SetStopped`) the way 13.5 does; `quickjs.c` equals 13.5's except our dumps guard, and `tests/quickjs_host_test.c` is 13.5's unedited file.
- widget-sandbox: `third-party/widget-sandbox/widget-sandbox` = klaipher/widget-sandbox `nanogram` 1b21a48e (Telegram v0.6.3 line + Mac remote engine; nested QuickJS = klaipher/quickjs). Replaces the vendored v0.5.0 subset. Ours stay: BUILD, `WidgetSandboxIntl.swift`, the three policy test hosts. Since 13.5 (a779a510: the files of Telegram's bot-profile branch 733594c that 13.5 vendors, nested QuickJS 5c5b5d89) the runtime is upstream's and follows the v0.6.x limits (nesting 1024, 2,000 nodes, 4,000 canvas commands, 16 heavy boxes, layout budget 100000 + 50 boxes per element through `RenderTree::layOut`/`Runtime::stopForLayout`, 128 queries and 1,000 ms per task); our `renderWithinBudget` is retired. BUILD maps 13.5's `:VersionJSON` and `:PaintPolicyFixture` into the submodule. See `third-party/widget-sandbox/VENDOR.md`.
- Widget painter: `LayerTreePainter` draws at most 16 nested filters (`kMaxNestedFilters`, `canNestFilter`); deeper filters draw their content unfiltered (a backdrop's source replay continues the outer count), as widget-sandbox v0.6.5 `paint-filter-depth` asks of clients. Ours; upstream's iOS client has it in the engine's paint limit.
- twidget and gumbo: `third-party/twidget/twidget` = klaipher/twidget `nanogram` a4f5391c (Android line 4769d72 + Mac cc044e7b + the iOS litehtml and Apple-layer edits; the fork's NANOGRAM-CHANGES.md says which of the 91 edits are carried, adapted or dropped). gumbo (13 limit changes) is the fork's `litehtml/src/gumbo`, byte-identical to the old `third-party/gumbo/{src,include}`. Behaviour differences from the old copy: bidi through the fork's own `reorder_bidi` (edit 47 not carried), calc through the fork's expression registry (48, 49, 56), the fork's `<use>`/var() handling (57, 58); the fork's Apple layer adds the Mac renderer's paint cache, patch and selection APIs, unused here. 13.5 (a23d9781): 13.5's litehtml and Apple-layer edits (VENDOR edits 92-129 and 200-208) are merged three-way; 13.5's layout budget and the fork's share one counter (`layout_over_budget()` and `layout_exhausted()`; a document stays exhausted, which our runtime handles the same since it stops the widget at the first overrun); the fork keeps its repeating-gradient guard and var() budget instead of 13.5's variants; `LHHostSupport.h` equals 13.5's. `third-party/twidget/tests/*.cpp` are 13.5's files.
- wallet-engine: pinned to klaipher/wallet-engine `nanogram` 44ae85c7 (was i582/wallet-engine e59e0d89): adds TON Connect envelope encrypt/decrypt, NFT transfer preparation and key rotation preview with both delivery forms (from Android's fork). iOS behaviour is unchanged: the encrypted-comment recipient key is still verified by default (`trust_recipient_public_key` is an opt-in that iOS never sets). No dependency change. 13.5 (44a8b4f4): base moved to i582 88df18f8 (13.5's pin: gasless and normal transfer variants, `ExactWithMode`, signData previews, TON Center DNS), which 13.5's app code needs; `upstream-sync.json` now tracks wallet-engine as a fork pin.
- libyuv: `third-party/libyuv/third_party/libyuv` (same path) = klaipher/libyuv `nanogram` 947f5326 = upstream 0b8dd231 (version 1977) minus `BUILD.bazel`, `WORKSPACE.bazel` and `libyuv.bzl`. Blob ids of the old copy equal upstream's (0 differing); the BUILD is unchanged. Android and Mac move to the same commit in their stages.
- Deleted vendored libraries (2026-11-14): `third-party/libjxl`, `third-party/XMLCoder` and `third-party/Swift2D` are gone (upstream still ships them; nothing links them). `upstream-sync.json` `removed_libraries` lists them and `sync.py` names any file a release changes there; delete such files again after the merge. Upstream: no. Sync: delete again if a merge re-adds them.
- BoringSSL: `third-party/boringssl/src` = klaipher/boringssl `nanogram` 1c764cec = upstream tag 0.20261105.0 (3dc4b638, API version 45; was the vendored 2ea3200c, API 43) minus every Bazel file that makes a package or repository boundary. `third-party/boringssl/BUILD` and `BUILD.generated.bzl` are unchanged in logic (upstream's util.bzl flags did not change; the new .cc files, the removed ones and the asm lists come through `src/gen/sources.bzl`). Android takes the same commit. The Mac now builds this same source with CMake (core-xprojects/boringssl in the Mac repository); the Mac OpenSSL 3.5.9 is gone. `submodules/OpenSSLEncryptionProvider/Package.swift` defines `TELEGRAM_USE_BORINGSSL` for the Mac. Not built.
- nanogram-rust lock (2026-11-14): `third-party/nanogram-rust/Cargo.lock` is seeded from the merged locks with no downgrades against any of the three source locks (mtproto-engine da4b2170, wallet-engine 44ae85c7, tlottie 92df98dc). Version deltas against mtproto-engine's own lock, which iOS keeps using: flate2 1.1.10 to 1.1.11 and crc32fast 1.5.2 to 1.5.5 (both newer, taken from the merged lock); bitflags 2.13.1 to 2.13.2, cc 1.4.2 to 1.4.7, cfg-if 1.0.4 to 1.0.5, find-msvc-tools 0.1.10 to 0.1.13, log 0.4.33 to 0.4.34, rustix 1.1.4 to 1.1.5 and unicode-ident 1.0.24 to 1.0.26 are raised to mtproto-engine's versions (the first draft had them lower, a downgrade for mtproto-core and mio). Checked with `cargo check --locked --release` in scratch.
- Upstream sync knows the moved libraries (2026-11-14): `tools/dev/upstream-sync/upstream-sync.json` `moved_libraries` maps the paths upstream still vendors (FFmpeg, openh264, rnnoise, libprisma, sqlcipher, libyuv, quickjs, widget-sandbox, twidget, webrtc third_party, ogg, opusfile, webp, boost_regex, wamr) to our fork branch or official pin; `sync.py` names the fork to patch for every file a release changes there. Upstream: no (our tooling). Sync: none.
- QuickJS and widget-sandbox are bumped together (2026-11-14): `third-party/quickjs-ng/quickjs` and the QuickJS nested in `third-party/widget-sandbox/widget-sandbox` (`packages/ios/Sources/CQuickJS/quickjs`) are both klaipher/quickjs (7613b6b7 then; 5c5b5d89 since 13.5); keep them equal in every future bump (the manifest names both). Pins of openh264, rnnoise, libprisma, sqlcipher-amalgamation and twidget moved to the manifest's records commits. Where: `.gitmodules` gitlinks, `shared/shared-libraries.json`. Upstream: no. Sync: none.

### Differences added or changed by the 13.2 merge (2026-11-06)
- Lottie: upstream removed the C++ renderer it used before tlottie, and `LottieSettings`; iOS renders only with tlottie. Since 2026-11-11 the old renderer's submodule is gone here too: the Mac 13.2 merge dropped it as Telegram for macOS 13.2 did, so neither app builds it, as upstream. The Watch app kept a vendored copy until 2026-11-14, when it moved to tlottie too (next entry). Upstream: yes.
- Watch app stickers use tlottie, the phone's renderer (2026-11-14): the old vendored renderer package (Samsung v0.2 + 16 security cherry-picks) is gone; `Packages/TLottieKit` renders through tlottie's C API from `submodules/tlottie/tlottie` (same pin as the phone). tlottie is built as a no_std static library for arm64_32/arm64 watchOS and the simulator with a pinned nightly and `-Zbuild-std=core,alloc` (`Telegram/WatchApp/tools/build-tlottie-xcframework.sh`, run by the Bazel compile action and `tg watch`). `Telegram/WatchApp` is also now the source (the `tgwatch` repo is not available), no longer a synced snapshot. Where: `Telegram/WatchApp/`, `Telegram/prebuilt_watchos*`, `Telegram/CLAUDE.md`. Upstream: no (Telegram has no Apple Watch client in this form). Sync: none.
- Watch app libogg and libwebp are symlinks into the phone's submodules (2026-11-14): `OpusKit`'s `COgg` links framing.c, bitwise.c, crctable.h and ogg.h of `third-party/ogg/ogg`; `WebPKit`'s `WebPCore` links 133 files into `third-party/webp/libwebp` (same commits and bytes; the hand-written config.h files stay). libopus 1.6.1 in `OpusKit/Sources/COpus` is linked the same way into `third-party/opus/opus` (312 files; config.h stays hand-written). Where: `Telegram/WatchApp/Packages/{OpusKit,WebPKit}`. Upstream: no. Sync: none.
- Glass: matches upstream 13.2 by default (owner decision, revised). The luma clamp is installed on iOS 26 and 27 with upstream's ranges (`GlassBackgroundView.adaptiveLumaRange`: dark 0-0.874; light 0.22-1.0 on iOS 26, 0.125-1.0 on iOS 27). The Debug Settings switch for Apple's fully native glass was removed on 2026-11-07 (owner: it saves no battery; the clamp is one number per luma callback), so the clamp is always installed. Where: `GlassFixedLook`, `UIViewController+Navigation.m`. Upstream: same look, and since 13.5 upstream also looks up only the running OS's backdrop class name (our 13.2 single-lookup patch is gone; we keep only a `lumaClampInstalled` flag). Sync: none beyond the file's other entries.
- HLS: upstream's native player replaces the JS player we had optimised. Ours on top of it: the native part store plays a cached segment in place (`MediaBoxRanges` over the init and segment ranges, read by the FFmpeg reader with `startAt`; `HLSStreamingStorage.nativePartContent`), writing a temp file only for hardware AV1 (counted as `tempBoxHLS`); the playlist's byte ranges are overflow-checked and must all fit the file, the bandwidth estimate and dimensions are clamped (the Mac's 27ea951d); a muted inline video buffers 15 s ahead instead of 60 s (`hlsForwardBufferSeconds`, `HLSPlaybackController.setMaxBufferAhead`); hardware AV1 follows the device (`internal_isHardwareAv1Supported`) and the `ios_enable_hardware_av1` key is only a kill switch (present and false). Nothing changes what is sent to the server. Retry behaviour is upstream's (unbounded). Sync: keep `HLSNativePartStore`'s `MediaBox` parameter and the three `HLSVideoNativeContentNode` hooks when merging upstream's version. (The old open item, using our parts for cached segments, is closed.)

- State sync: the `State/Sync/` layout is upstream's. We differ in four small places inside it: `applyUpdateChannelState` writes nothing when the pts is unchanged and `applyUpdateMessageImpressionCount` writes nothing unless the view count grows (`UnchangedStateUpdates.swift`; the equal participants-count skip sits in `AccountMutableState.mergeChats`); and the `StaleChannelDiagnostics` log hooks (`UpdateInterpreter+Channels`, `ChannelPolling.pollChannelOnce`, `DifferencePolicy.applyDifferenceAnswer`; they return at once while logging is off). Nothing changes what is sent to the server. Sync: expect small conflicts in those three Sync files. Added later (perf/state-sync, 2026-11-11; none changes what is sent that upstream would send, except that byte-identical repeats are not): the read-state sync sends an accepted read mark once (`ManagedSynchronizePeerReadStates` compares operations by `PeerReadStateSynchronizationOperation.syncPayload`; new `PeerReadStatePushLedger.swift`; `SynchronizePeerReadState.pushPeerReadState` skips and records; the ledger is handed through `AccountStateManager` -> `FinalStateReplayer` -> `replayFinalState` -> `ReplayContext.readStatePushLedger` and noted in `StateReplay+ReadStates` `applyResetReadState` / `applyUpdatePeerChatUnreadMark`); read-state validation skips its `getHistory(limit: 1)` probe when a cloud message is stored (`dialogReadState`); `AccountStateEventHub.dispatch` opens no Postbox transaction when there is nothing to read; Postbox slow-view diagnostics (`combinedView(keys:file:line:)`, `ViewTracker.liveViewCountsDescription`). Since 13.5 there are two update paths: the old synchronizer and upstream's Lean sync core (`State/Core`, `TelegramCore/Sources/SyncCore`, Debug `useLeanSyncCore`). The push ledger and the probe skip apply on both (a08678596: `SyncCoreReadStateExecutors` answers an accepted mark `pushed` with no request, records a push only when every request succeeded with no server state noted meanwhile, notes the validation's dialog in the ledger, and skips the probe when a cloud message is stored), and so do `StaleChannelDiagnostics` (the core path's channel difference/too-long/reset commits in `SyncCoreChannelExecutors`), the server-hash sticker lists and the history-validation no-rewrite. The retry backoff is upstream's R-4 (`readStateRetryDelay`: 0.2 s per failure, at most 5 s, chat kept busy; our 1-30 s wait from 0f25ad665 is gone, the 30 s cap is an open owner decision), and upstream's R-2 keeps the local mark and pushes it instead of retrying. `docs/state-sync.md` describes both paths. Sync note for upstream merges: `Sync/StateReplay.swift`, `StateReplay+ReadStates.swift` and `FinalStateReplayer.swift` carry one extra optional parameter (`readStatePushLedger`), and `SyncCoreReadStateExecutors.swift` takes the ledger too; on a conflict keep upstream's body and re-add the parameter and the two `note(...)` calls, and if upstream changes `PeerReadStateSynchronizationOperation` or the push in `SynchronizePeerReadState.swift`, re-check `syncPayload` (it must cover everything the push sends) and that the ledger still records only a push whose requests all succeeded.
- History-fill confirmation: upstream's 200-id `messages.getMessages` is unchanged, but ids left out of a short answer (fewer entries than ids asked, no `messageEmpty`) stay stored and their hole is reopened (`StoredMessageConfirmation.unconfirmed`); upstream deletes them. On the Lean sync core path (13.5) upstream's `SyncCoreHistoryExecutors` closes nothing for such ids, a different but compatible rule we keep.
- Kept removed (ours): in-app updater, AppCenter, notification content extension, share-to-Telegram-team crash log.
- Debug Settings: upstream's seven new "legacy"/trace switches added to our curated list; widget debug tools, pts-limit override and remove-models not taken. 13.5: its rows for chat list legacy, settings v2, profile v2, speech models, the concurrent audio session, deleting local transcriptions, call video debug controls, screen share as camera, AV1 screen sharing, the two DRED overrides, the SIM plan check and `useLeanSyncCore` are taken (all ordinary visible rows); not taken: the widget rows (`widgetsInExtension`, `widgetEngine`; ids 88/89 stay retired), "[WIP] OS mic mute", chat companion, the pts-limit override, remove downloaded models, record/send dictation audio and export sync recording (both send files outside `presentDebugLogExport`; they would need a `DebugLogExportKind`: owner decision). Tests: `DebugControllerEntriesTests` (ca52cfde8).
- Lint cleanup of 13.2 lines (fix/lint-13-2): we now differ from upstream in about 100 files, only to remove force unwraps (`!`), force casts (`as!`) and trapping Int32 timestamp arithmetic that the pre-push guardrail blocks. Behaviour for valid input is unchanged. A future upstream merge will conflict on these lines: take upstream's version, then re-run `tools/dev/lint/tglint.py lint --commits origin/main..HEAD` and redo the fixes (patterns: `dict[k, default: []].append`, `Int32(clamping: Int64(x) + N)`, guard-`as?`). Files: `submodules/TelegramCore/Sources/{Account/AccountIntermediateState, State/AccountStateEventHub, State/Holes, State/Sync/{ChannelPolling, StateReplay+Finalize, StateReplay+Messages, StateReplay+Peers, StateReplay+Settings, StateReplay+StateAdvance, StateReplay+Typing, SyncSnapshot, UpdateInterpreter, UpdateInterpreter+Typing}, TelegramEngine/Messages/{ReplyThreadHistory, Stories}}.swift`; `submodules/TelegramCore/Tests/StateSync/*` (`self.baseDate + N` became `self.baseDateOffset(by: N)`, helper in `StateSyncTestCase.swift`); `submodules/Postbox/Tests/RecentlyDeletedMessagesTests.swift`; `submodules/{AvatarNode, BrowserUI, Display/Source/TextNode, InstantPageUI, MediaPickerUI}`; `submodules/TelegramUI/Sources/{ChatController, Chat/ChatControllerLoadDisplayNode, TelegramRootController}.swift`; `submodules/TelegramUI/Components/{CameraScreen, Chat/ChatMessageBubbleItemNode, ChatMediaEditorScreen, ChatMediaSend, CoreList/CoreListDemoTests, InteractiveTextComponent, MediaEditor, MediaGrid, MessageWidget, PeerInfo/PeerInfoScreen, PeerInfo/PeerInfoVisualMediaPaneNode, ShareScreen, StaticGlassBackground, Stories/StoryContainerScreen}`; `build-system/WidgetIDL`; `Tests/WidgetHarness`.

### Differences added or changed by the 13.5 merge (2026-12-01)
Merge d1da73746 of `release-13.5` (91a390571), follow-ups up to 8b64e8b2f; details and commits in CHANGELOG.md (Unreleased). Entries above that changed carry "13.5": message widgets, calls and 1:1 call audio, WebRTC third-party, wallet, CoreList, iPad keyboard, libopus, SwiftMath, the shared-library forks, state sync, Debug Settings, transcription, audio retry, iOS 26.0 tooling, toolchain, broadcast playback, Postbox, Siri.
- Audio on the concurrent session (ffc4a9908): upstream 13.5 made `ConcurrentManagedAudioSession` the default and moved the port helpers into `AudioSessionBackend.swift`. Ours there: ports logged by label, never by name (also in upstream's new output-state line); the input-state line also logs outputs, category, mode, options and the iOS 26 high-quality Bluetooth state; `audioSessionOutputs` reports the loudspeaker when the active output is built-in, no headphones are on and the route goes to the loudspeaker (7aa6153d8); the missed-loudspeaker re-apply (533570d40) is a shared `VoiceChatOutputModeRequests` used by both sessions; the release retry gate (see "Modernization"); `SystemAudioSessionBackend.setConfiguration` adds `.bluetoothHighQualityRecording` on iOS 26 for voice and round-video recording, with a fallback without it. Upstream: no. Sync: expect conflicts in `AudioSessionBackend.swift`, `ConcurrentManagedAudioSession.swift` and `SystemAudioSessionBackend.swift`; tests `AudioSessionOutputStateDescriptionTests`, `AudioSessionOutputsTests`, `ConcurrentManagedAudioSessionTests`, `ManagedAudioSessionDeactivationRetryGateTests`, and the `tools/dev/source-guards` audio-log guard (it reads `AudioSessionBackend.swift`).
- iPad translation anchor (4151287a5, 36127f383): the chat's translate action calls upstream's `openTranslateScreen(inputText:canCopy:sourceMessageId:)` (`ChatControllerOpenTranslateScreen.swift`), which passes `translationSourceRect(messageId:)` to the sheet, so the popover anchors at the message, rich messages included. Upstream: no (no source rect). Sync: keep the parameter and the `sourceRect` argument.
- Header-flick coast at 120 Hz (bddf28dbe, 874aea47a): upstream 13.5 moved the profile header's flick hand-off from SparseItemGrid into `MediaGridView.transferVelocity`/`stepVelocityTransfer` with a fixed step per display-link tick, which coasts twice as far and fast at 120 Hz. Ours scales each step to the tick length (`mediaGridTransferVelocityStep`, Display's `listViewTransferVelocityStep` formula; the same steps as upstream at 60 Hz). SparseItemGrid's copy is removed (9626d4c1a). Upstream: no. Sync: keep the scaled step when upstream touches `stepVelocityTransfer`; tests `MediaGridCoastTests` (MediaGrid xcodegen project).
- Shared-data keys: upstream 13.5 took key 24 for `companionSettings`, which our `nanogramFeaturesSettings` has used since 2026-11-14, so ours keeps 24 and `companionSettings` is 26 (`PostboxKeys.swift`). Upstream: no. Sync: Swift rejects a duplicate raw value, so an upstream key at 26 fails to compile; move one of them, never reuse 24.
- Share extension account order: the account the share names, then upstream's Saved Messages rule, then the suggestions account (`ShareExtensionContext.swift`, with its private `ShareControllerSwitchableAccount` as upstream). Upstream: partly.
- Notification Service: caller-letter avatars take the id-derived `AvatarPlaceholderColors` gradient as the app's `AvatarNode` picks it (a `.max`-namespace id is drawn gray). Tests: `NotificationAvatarColorTests`.
- Voice recorder taps (dictation) get whole 20 ms encoder packets from the recorder's ring instead of raw unit buffers (`ManagedAudioRecorder.swift`). Same format, smaller chunks. Upstream: no.
- Channel read metrics: `MessageReadMetricsTracker` heartbeats every 1 s instead of upstream's 0.1 s and splits time exactly at the activity cutoff, on upstream 13.5's tracker. Upstream: no. Sync: re-check against upstream's `ReadMetricsContractTests` (real-time).
- Mac Catalyst static intro (new in 13.5, `RMIntroViewController.m`): loads Nanogram's sphere and comet artwork instead of Telegram's, which the bundle lacks (1e9f29529; `tools/dev/lint/branding.py`).
- Upstream sync tooling: `tools/dev/upstream-sync/upstream-sync.json` has a `kept_in_tree` list (svt-av1, lean-runtime, SwiftMath: libraries 13.5 added or vendors that we keep in place instead of forking), tracks wallet-engine as a fork pin and tinyasr/tinylid as official pins, and `sync.py` works from a shallow clone (507466158). Upstream: no.
- Superseded by upstream 13.5 (no longer a difference): the read-state retry wait (0f25ad665, now upstream's R-4), `PeerStoriesSynchronizationRunner` (upstream's O-3 `mergedIndex` fix), the Siri `([], nil)` fallback (upstream's Optional `getCurrentRecords`), the single glass-class lookup, the widget runtime's `renderWithinBudget` and query counting, Display's truncating battery rule in Power Saving (786dd7a63: upstream's rounded rule, 0.153 counts as 15 %), dropping a stored leading BOM, tgcalls' group video sink and empty-ssrc guard and our earlier SCTP picks, and 11 of the 12 tg_owt WebRTC fixes (M159 has them).
- Dropped with code upstream deleted: our tgcalls livestream player changes (hidden-stream decode suspend, VideoToolbox livestream decode, null-codec guard, bounded frames per tick), the legacy engine's arm64 H.264 change and the broadcast connected-delay timer. Re-applying any of it to upstream's app-side player is an owner decision.

### Chat open: wallpaper pattern prewarm (iOS, always on)
- What: after launch and after each chat wallpaper change, `TelegramRootController` asks `WallpaperPatternPrewarmer` (WallpaperBackgroundNode) to render the pattern of the chat wallpaper on a utility queue into `WallpaperBackgroundNodeImpl.cachedPatternImages` (shared slot) under the key the chat looks up. The first chat open then hits the cache instead of drawing the pattern (~36 ms) on the main thread. Always on (the Debug Settings switch was removed 2026-11-08).
- Where: new file `WallpaperPatternPrewarmPlan.swift`; additions at the end of `WallpaperBackgroundNode.swift` (an extension of `WallpaperBackgroundNodeImpl` and `WallpaperPatternPrewarmer`); a few lines in `TelegramRootController.swift`. The pattern colour rule is duplicated from `loadPatternForSizeIfNeeded`; keep them in step on sync (a difference only makes the chat miss).
- Upstream: no.
- Not done: per-chat wallpapers, iPad, landscape, plain and gradient wallpapers (nothing to render or size unknown).

### Media UI performance
- What: shared `CIContext` for sticker cutouts, one Metal render command queue per device, memory-mapped reads of complete photo files, status publishing only with a subscriber. Sticker nodes and GIF-grid tiles decode on upstream's single shared queues (no parallel-decode option).
- Where: `submodules/AnimatedStickerNode`, `submodules/AnimationCompression`, `submodules/PhotoResources`.
- Upstream: no.
- Sync: expect conflicts in `AnimatedStickerNode.swift` (status, background gate). `BatchVideoRenderingContext.swift` uses upstream's single queue but carries other fork changes (VideoToolbox reader budget c2c22996a, looping-reader rewind 019e83797, MPEG-4 Part 2 tiles 3847647fa): expect conflicts there too. Tests: `//submodules/AnimatedStickerNode:AnimatedStickerNodeTests`, `DebugControllerEntriesTests.testRetiredParallelDecodeKeysAreIgnored`.
- Gallery text and barcode recognition (`ImageContentAnalysis`, 2026-12-02): one recognition at a time on its own `.utility` queue (`ImageRecognitionQueue`), the photo's image made only when its turn comes, a photo swiped past before its turn never recognized, and a cancelled recognition never caches an empty result. Upstream runs `VNImageRequestHandler.perform` synchronously on a global queue, uncancellable, one blocked thread per photo (40 in the owner's 0x8BADF00D kill of 2026-11-28).

### Voice transcription on the device: engine choice, languages, server on request (2026-12-02)
- What: voice and video messages are transcribed on the device for every account, Premium or not (Settings > Nanogram Features > VOICE TRANSCRIPTION > "On-Device Transcription", on by default). The language always comes from upstream's tinylid (or, before tinylid is downloaded, the first chosen language), never from the device's locale. "Engine": Automatic (default: tinyasr where one of the server's packs writes the language, otherwise Apple's on-device recognizer in that language) or Apple First (Apple's recognizer where it has the language: `SpeechTranscriber` when it supports the locale and the device has it, else `DictationTranscriber`; tinyasr for languages Apple lacks, such as Ukrainian on most phones). A missing model or a failed step goes to the plan's next engine; silence does not. "Languages": the tinyasr catalog plus Apple's supported locales, the chosen ones always listed, each with its state (Downloaded / Not downloaded yet / Downloads when chosen / Downloading n% / Couldn't download / Not available on this phone; a row's tap chooses it, "Download Chosen Languages" is the action); English, Russian and Ukrainian chosen by default. Where on-device transcription can't run, the rows say so and nothing downloads. Turning the feature on, choosing a language or changing the engine downloads at once what they need (tinylid, the VAD and the packs through upstream's `SpeechModelLibrary.ensure` with `updatingOlder`, so an explicit tap also works on cellular; Apple's models through `AssetInventory`, with a message when the phone's reserved-language limit is reached, and the reservation released when a language is unchosen). "Show 'Transcribe on Server' Button" (on by default).
- Server on request (owner's design, never automatic): under a finished on-device transcription or its failure reason the bubble shows "Transcribe on Telegram Server" when the account is Premium, the group is boosted enough, or free trial transcriptions are left on an incoming message (as upstream's trial); never in secret chats. The trial count ("N left this week") is shown only when a server answer gave it (TelegramCore's stored count defaults to 1 and is lifted to 1 after a config refresh; we keep the count of the last answer per account, `LocalMessageTranscription.noteServerAnswer`, valid for a week while TelegramCore's value still matches), otherwise "free this week"; a passed cooldown brings the trial back (TelegramCore keeps 0 until a config refresh). A tap runs the server trial checks, keeps the device's text (`nanogram.serverChoice` derived data), calls `forgetOnDevice` and `transcribeAudio`; on an error (flood wait, server error) the device's text or failure comes back. The server's text replaces the device's; "Show On-Device Text" brings the device's text back without transcribing again and keeps the server's (`nanogram.serverText`), so "Show Server Text" returns to it without a request (no trial used; the restored text has no transcription id, so it can't be rated). A transcription asked of the server is not made anew on the device when opened again. The lines are tapped through the file node's own tap only (the bubbles ignore that point), are left out of copied or shared selections, and are VoiceOver actions on the message.
- Transcribe when the device can't run it: with On-Device Transcription on but the killswitch set, no model list, or a device without tinyasr, Transcribe stores the failure "On-device transcription isn't available on this phone right now." (`LocalTranscriptionFailure.unavailable`) with the server line under it, instead of asking the server by itself (`TranscribeButtonRoute`). Upstream sends such a message to the server.
- Quality hint: when the device's text looks poor the server line is bold and "This may be inaccurate." is shown. Signals (`TranscriptionQualityGate`, stored as `nanogram.quality`): tinylid unsure (under its 0.60 bar, `other` on top, or no verdict), nothing written or a failure, the repetition gate (at least 6 words and under 30% different), and fewer than one word in 4 s for messages of 8 s or more.
- Gate: on-device message transcription ignores the `speech_to_text` app config (enabled/premium/disabled), since it costs Telegram nothing (`NanogramOnDeviceGate`); the `ios_killswitch_disable_dictation` killswitch, the server's model list and the device check still apply. Upstream's Data and Storage > Transcription screen still requires `speech_to_text` (it also holds dictation settings) and stays consistent: its On Device choice is the same `SpeechRecognitionSettings` value, which our switch writes for Premium and without; Nanogram's default for Premium is on (upstream: off).
- Removed (old behaviour, gone): the old path that ran Apple's `SpeechTranscriber`/`SFSpeechRecognizer` in `Locale.current` behind "On-Device Voice Transcription" (`ExperimentalUISettings.localTranscription`). It wrote a Ukrainian message on an English-language phone as "No, no, no...". `submodules/Media/LocalAudioTranscription` is back to upstream's file (no caller in Nanogram); our `SpeechAnalyzerTranscription.swift`, `TranscriptionSupport.swift` and their tests are gone. The old switch's "on" is migrated once to the new switch (`migrateNanogramOnDeviceTranscriptionIfNeeded`); its "off" (also its default) leaves the new default.
- Not done: no ru/uk double pass (tinyasr exposes no score to compare two runs). Apple results carry no word times (no highlight while playing).
- Privacy: audio and text stay on the device unless the person asks Telegram's server: by tapping "Transcribe on Telegram Server", or by tapping Transcribe with On-Device Transcription turned off (the message is already on Telegram's servers; the tap asks Telegram to transcribe it). Apple's models come from Apple; tinyasr's from Telegram's `messages.getTranscriptionModels`.
- Engine details: without a tinylid verdict (tinylid not on the phone yet, too little speech) only the guessed language's first engine is tried, so Automatic never hands a guessed language to Apple when tinyasr's pack can't be had (that was the original "No, no, no..." bug on a phone offline). Apple's pass is cancelled with the job (a dictation, a memory warning): `TranscriptionCancellation` cancels its task and download and lets the transcriber's queue go at once; its audio is converted 10 s at a time as the analyzer reads it. Data and Storage > Transcription lets Cloud-based be chosen without Premium when the weekly trial exists, as our switch does, and its footer points to Voice Transcription.
- Where: `ChatInputDictationEngine/Sources/NanogramTranscription.swift` (routing, quality gate, server-button rules, gate; tests `NanogramTranscriptionTests`), `MessageTranscriber.swift` (`runNanogram`), `MessageTranscriberNanogram.swift`, `ChatInputDictation/Sources/NanogramAppleSpeech.swift`, `NanogramTranscriptionDownloads.swift`, `NanogramTranscriptionNotes.swift`, `ChatInputDictationMessageTranscriber.swift`, `LocalMessageTranscription.swift`, `ChatMessageInteractiveFileNode.swift` (the lines under the text, `transcriptionActionAtPoint`), `ChatMessageFileBubbleContentNode`/`ChatMessageInstantVideoBubbleContentNode` (taps), `NanogramFeaturesController.swift`, `NanogramFeaturesSettings` (`transcriptionEngine`, `transcriptionLanguages`, `transcribeOnServerButton`), `SpeechRecognitionSettings` (Premium default, `settingOnDeviceTranscription`), `NanogramTranscriptionMigration.swift`, `Localizable.strings` (`Message.AudioTranscription.TranscribeOnServer*`, `MayBeInaccurate`, `ShowOnDeviceText`, `ShowServerText`, `TranscribeOnServerFree`, `ErrorUnavailableOnDevice`, `SpeechToText.VoiceMessagesInfoNanogram`), `LocalTranscriptionFailure` (`unavailable`), `ChatMessageBubbleContentNode.nanogramAccessibilityCustomActions`, `SpeechToTextSettingsScreen` (trial allows Cloud-based).
- Upstream: 13.5 transcribes on the device with tinyasr only, never asks the server for a message while on-device is on, gates it with `speech_to_text`, and leaves it off for Premium by default.
- Sync: `MessageTranscriber.run` hands over to `runNanogram` after upstream's `decide`; keep the tinyasr pass as `writeWithTinyASR`. `LocalMessageTranscription.isEnabled` uses `NanogramOnDeviceGate`. Re-apply the file node's suffix lines (search "Nanogram: under a finished on-device transcription") and the two bubble taps. tinyasr stays at upstream's pin.

### Live location: stationary-aware updates
- What: live location alone (Always access, no compass) runs on `CLLocationUpdate.liveUpdates(.default)` with a
  `CLBackgroundActivitySession` (and `CLServiceSession` on iOS 18) instead of `CLLocationManager`; the 10 m filter is
  re-applied in code. On by default (owner decision 2026-12-01, battery first; no energy measurement recorded yet).
  Opt-out, DEBUG builds only since 2026-12-01 (App Review 5.6): the default `NanogramStationaryLocation` set to false
  (`defaults write` or `-NanogramStationaryLocation NO`; no UI row); release uses `deviceLocationStationaryUpdatesShippedDefault`. If the stream ends by itself, live location falls back to `CLLocationManager` for the rest of the process.
  A screen needing the heading (map, location picker) keeps `CLLocationManager`.
- Why: GNSS stayed powered for up to 8 h while the user was stationary.
- Where: `submodules/DeviceLocationManager` (`LiveLocationUpdates.swift`).
- Upstream: no.
- Sync: additive; re-apply the backend choice in `updateTopMode` and the `liveUpdatesEnded` fallback. Tests:
  `//submodules/DeviceLocationManager:DeviceLocationManagerTests` (`LiveLocationBackendTests`).

### Watch app modernization (2026-11-14, branch mod/watch; behaviour changes behind switches, off by default except `widgetSnapshot` and `backgroundRefresh`)
- What: twelve specs from the modernization audit, for `Telegram/WatchApp`. A switch is a `UserDefaults` bool `nanogram.watch.<name>` (`WatchFeature`, `WatchFeatureFlags.swift`), so a Debug-configuration scheme or test run flips it with a launch argument (`-nanogram.watch.longFormAudio YES`); a release build reads only `defaultValue` (App Review 5.6, 2026-12-01). Off by default except those in `WatchFeature.shippedOn` (`widgetSnapshot`, `backgroundRefresh`); the owner turns the others on after a device check by adding them to `shippedOn`.
  - `longFormAudio` (IOS-WATCH-AUDIO-1, WATCH-AUDIO-1): music files get the long-form route policy (Bluetooth headphones through the system route picker), async activation, Now Playing and remote commands (play, pause, skip 15 s). `UIBackgroundModes: audio` is not declared while the flag is off (removed 2026-12-01 from Info.plist and project.yml, App Review 2.5.4/5.6); add it back in both files when `longFormAudio` joins `shippedOn` (the App Store rejects `WKBackgroundModes` audio, ITMS-90362; 593cbbfb0). Mode is `.default` (music), not `.spokenAudio`. Voice notes, recording and video sessions are unchanged.
  - `chunkedVoiceDecode` (WATCH-MEM-1): `OpusKit.OpusChunkedDecoder` and streamed playback; first sound after about 100 ms of audio is decoded, 3 one-second buffers in flight, instead of the whole note first.
  - `offMainStickerRender` (WATCH-GPU-1): `LottieFrameRenderer` actor rasterises tlottie frames off the main actor, late frames are dropped, 24 Hz in Low Power Mode.
  - `messageWindowTrim`, `fileProgressThrottle` (WATCH-LIST-1): the open chat keeps about 120 messages; progress-only `updateFile` events reproject once per 5%. The cached sort per window revision has no switch (pure).
  - `localizedTdlibParameters` (WATCH-I18N-1): real language code, app version and OS version in `setTdlibParameters`. Server-visible; the owner decides.
  - `widgetSnapshot` (IOS-WATCH-WIDGET-1): the app writes counts and chat titles (never message text) to the App Group `group.org.klaipher.Nanogram.watch`; the widget reads them.
  - `backgroundRefresh`, `pushRegistration` (WATCH-INT-1): see below.
  - ATS: `NSAllowsArbitraryLoads` stays (TDLib's watchOS transport is plain HTTP to data-centre IPs over NSURLSession; IOS-WATCH-ATS-1 was reverted by 122d30a37). No switch: WATCH-SIMD-1 (vDSP RMS, allocation-free tap, 20 Hz meter updates), WATCH-API-1 (Double Tap on record start/stop/send and both Replay buttons; start/stop/success haptics).
- Widget (IOS-WATCH-WIDGET-1, shipped in the iOS build; remaining checks in `Telegram/WatchApp/WatchWidget/OWNER-STEPS.md`): `WatchWidgetExtension` is a target of `project.yml` and the committed `tgwatch.xcodeproj`, embedded in the watch app (`PlugIns/WatchWidgetExtension.appex`, bundle id `<watch app id>.widget`, so `org.klaipher.Nanogram.watchkitapp.widget`). The Bazel rule's bundle id now reaches xcodebuild as `TG_WATCH_BUNDLE_ID` (a `PRODUCT_BUNDLE_IDENTIFIER` override would rename the widget too). Both targets carry the App Group `group.org.klaipher.Nanogram.watch` (`WatchWidget/*.entitlements`). `prebuilt_watchos_patch.sh` signs the extension with its own profile (`--watchWidgetProvisioningProfile`, `tg` passes `WatchWidget.mobileprovision`) and the app with the group in its profile; without profiles both are signed ad hoc with the group so a TestFlight export keeps it. A signed app with no widget profile, or a profile without the group, stops with the fix. `tools/dev/device_signing.py profiles` now creates the `WatchApp` and `WatchWidget` profiles; Xcode registers the group from their entitlements. `widgetSnapshot` and `backgroundRefresh` default to on (`WatchFeature.shippedOn`; in a Debug configuration a launch argument or defaults value of NO turns one off). `backgroundRefresh` needs no portal capability and keeps the summary fresh while the app is closed (about every 30 minutes within the system budget); the cost is a short TDLib catch-up per wake. `project-widget.yml` is now only an Xcode automatic-signing overlay. Remote (Tart/darwin-containers) builds do not forward `--watchWidgetProvisioningProfile`; they resolve `WatchWidget.mobileprovision` from the codesigning material.
- Accounts (2026-12-01, App Review 5.6): the chat list has a visible "Accounts" toolbar button (`person.2`, `accountSwitcherSheet(toolbarButton: true)`) that opens the switch / log-out dialog; the 0.6 s whole-screen long press stays as an extra (still the only way on the sign-in screens: open). An account is removed with a "Remove" swipe action and the existing confirmation (upstream: a row long press). Upstream's long press on "+ Add account" that offers "Test (developers)" is DEBUG-only. Where: `Accounts/AccountsListView.swift`, `Accounts/AccountSwitcherSheet.swift`, `Chats/ChatListView.swift`. Tests: WatchAppTests (`testEmptyStoreReadsTheShippedDefaults`, `testAudioBackgroundModeIsDeclaredOnlyWhenLongFormAudioShips`).
- Push (owner steps): `pushRegistration` registers the watch's APNs token with TDLib (`registerDevice`, a new device on the account: server-visible). It needs Push Notifications on the watch App ID, an `aps-environment` entitlement in the Bazel signing, and, to be useful, a notification service extension that decrypts Telegram payloads (shared logic with the iOS NotificationService); that extension and the foreground-presentation delegate are not written. Without them pushes arrive as encrypted placeholders.
- Why: the audit (`wt/forks/modernization/watchos.md`) found these gaps and costs; each fix is small and isolated, none was built or run here.
- Where: `Telegram/WatchApp/` (sources, `project.yml`, `project-widget.yml`, `Shared/`, `WatchWidget/`, tests under `Tests/WatchAppTests` and `Packages/OpusKit/Tests`), `Telegram/WatchApp/BUILD` and `Telegram/prebuilt_watchos_compile.sh` (the widget sources are build inputs; only `OWNER-STEPS.md` is excluded), `Telegram/prebuilt_watchos.bzl` and `prebuilt_watchos_patch.sh` (sign the widget), `build-system/Make/Make.py`, `tools/dev/tg`, `tools/dev/device_signing.py`.
- Upstream: no for these specs. Upstream's release imports carry their own `Telegram/WatchApp` tree (since release-13.1.1); ours differs in most files and is the source.
- Sync: upstream watch changes arrive as conflicts in our tree; take what we lack by hand. `tgwatch Watch App/Messages/ReviewVoiceBubble.swift` (upstream, never referenced) is deleted here with its `tgwatch.xcodeproj` entries; an upstream edit to it shows as a modify/delete conflict: keep it deleted unless something calls it.

### Modernization: shared core performance items (iOS and Mac, 2026-11-14)
- What: MtProtoKit AES-IGE decrypt is one fused ARMv8 AESD/AESIMC loop on arm64 (the CommonCrypto per-block code stays as `MyAesIgeDecryptReference`); first-frame cache representations complete when the decoded frame is nil or the JPEG encode fails; GraphCore `DisplayLinkService` uses a `CADisplayLink` on iOS; a failed audio-session `setActive(false)` retries through `queue.after` with a generation guard instead of `Thread.sleep(2.0)` (since 13.5 in both sessions: upstream's new default `ConcurrentManagedAudioSession` had the same 2 s sleep on its queue; ffc4a9908 gives it the `ManagedAudioSessionDeactivationRetryGate` retry, which also requires no holders, configuration or CallKit session). iOS `ThreadPool(threadCount:threadPriority:)` workers run at the mapped QoS class (0.9+ user-initiated, 0.4+ default, lower utility) like the Mac's, instead of upstream's raw `threadPriority`; gallery scrub previews (`MediaPlayerFramePreview`) decode H.264/HEVC of 1920+ on the long side in VideoToolbox (`UniversalSoftwareVideoSource(hardwareDecode:)`, software on failure; upstream decodes them in software). Both are the default with no switch (owner decision 2026-12-01). Software AV1 of 720p and up decodes on min(cores, 8) dav1d threads on the Mac only; iOS keeps upstream's single thread (`FFMpegSoftwareDecodeThreads`). Later changes: AES key schedule cleared after use; GraphCore2 iOS branch removed (only GraphCore uses CADisplayLink); first-frame JPEG classification is iOS-only (not in the Mac build). MTProto AES-CTR runs through CommonCrypto's CTR mode (a566a4706).
- Where: `submodules/MtProtoKit/Sources/MTAes.{m,h}`, `submodules/SSignalKit/{SwiftSignalKit,SwiftSignalKit2}/Source/ThreadPool.swift`, `submodules/MediaPlayer/Sources/{FFMpegSoftwareDecodeThreads,UniversalSoftwareVideoSource,MediaPlayerFramePreview}.swift`, `submodules/TelegramUI/Sources/FetchCachedRepresentations.swift`, `submodules/GraphCore/{Sources,GraphCore2/Sources}/Helpers/DisplayLinkService.swift`, `submodules/TelegramAudio/Sources/ManagedAudioSession.swift`.
- Upstream: no. Sync: expect conflicts in `MTAes.m` (keep upstream's body as the reference function), `FetchCachedRepresentations.swift` (two first-frame blocks), `ManagedAudioSession.swift` and `ConcurrentManagedAudioSession.swift` (`applyNone`) and `ThreadPool.swift` (keep the QoS init over upstream's `threadPriority`). Tests: `ThreadPoolConfigurationTests`, `FFMpegSoftwareDecodeThreadsTests`, `UniversalSoftwareVideoSourceHardwareDecodeTests`, `FFMpegHardwareFallbackTests`.

### Software video sources start their thread when the first bytes are on disk (iOS and Mac, shared core, 2026-12-02)
- What: `UniversalSoftwareVideoSource` without `automaticallyFetchHeader` (every caller: chat video first-frame representations, gallery scrub previews) waits on a MediaBox subscription for the first 64 KB of the file (or the whole smaller file) before it starts its decoding thread; frame requests made earlier are kept by `UniversalSoftwareVideoSourceStartGate` and run in order once it starts. Upstream starts the thread at once and its first header read waits on a semaphore for bytes nobody may fetch, for as long as the owner lives.
- Why: MetricKit snapshots (2026-11-13..28) held 1-5 such threads parked in the header read.
- Where: `submodules/MediaPlayer/Sources/{UniversalSoftwareVideoSource,UniversalSoftwareVideoSourceStartGate}.swift`.
- Upstream: no. Sync: keep the gate in `UniversalSoftwareVideoSource.init`, `deinit` and `takeFrame` when upstream touches them. Tests: `UniversalSoftwareVideoSourceStartGateTests`, `UniversalSoftwareVideoSourceStartTests` (iOS only).

### For You feed rows update their time by a one-shot timer (iOS, 2026-12-02)
- What: `NewsFeedPostComponent` schedules one timer for the second its compact time changes (`newsCompactTimeNextChange`) instead of upstream's 0.5 s repeating timer per row in the window.
- Why: ~2 wake-ups a second per row, in the background too (energy report of 13.5: 1920 wake-ups/min).
- Where: `submodules/TelegramUI/Components/News/NewsFeedComponents/Sources/NewsFeedPostComponent.swift` (`updateTimeTimer`), `submodules/TelegramUI/Components/News/NewsFeedSupport/Sources/NewsCompactTime.swift`.
- Upstream: no. Sync: keep our `updateTimeTimer` when upstream changes the row's time display. Tests: `NewsCompactTimeNextChangeTests`.

### iOS 26.0 minimum (deliberate difference from upstream)

- What: `minimum_os_version` is "26.0" in `Telegram/BUILD` (upstream: 15.0). Nanogram-added code (Glance widgets and activities, App Intents, the Apple speech recognizers for voice transcription (`NanogramAppleSpeech`), the `Camera*Policy` files, `AllWidgets` in `TodayViewController.swift`, the live-location backend) has no iOS < 26 availability gates, except the iOS 17/18 checks around `CLServiceSession` in `LiveLocationUpdates.init` and `stop()` (still to remove; the session properties are typed `AnyObject`). Upstream-origin checks (`SharedWakeupManager` 26.0 guards, `Camera.swift` attribute, the 13.0/16.0 blocks in `LocalAudioTranscription.swift`) stay as upstream wrote them.
- Why: owner decision 2026-11-14, to use the whole baseline (A13/A12 and newer, current OS features, hardware codecs) without fallback paths.
- Upstream: no. Upstream files keep their `#available` checks; do not mass-edit them. On sync, keep this value in `Telegram/BUILD` and new upstream gates stay as they come. The Mac app is separate (macOS 15, Apple Silicon): shared code keeps its macOS paths.
- Build baseline (stream 1): `tools/dev/set-min-os.py` makes every BUILD file follow `Telegram/BUILD` (upstream test targets carry 15.0); native-library scripts (`submodules/ffmpeg/.../build-ffmpeg-bazel.sh`, `third-party/{opus,webp,libjpeg-turbo,td,dav1d,libvpx}`) use 26.0 on their iOS arms and keep macOS arms at 14.0; `.bazelrc` adds `extra_rustc_flags=-Ctarget-cpu=apple-a12` and the deprecation downgrade (`-Wno-error=deprecated-declarations`, `--@build_bazel_rules_swift//swift:copt=-Wwarning` and `...copt=DeprecatedDeclaration` (the native `--swiftcopt` was removed in Bazel 8)). The CPU is the compiler default for the 26.0 floor (apple-a12); no `-mcpu`. Do not use apple-a13 (A12 iPads lack dotprod/sha3). Watch app stays 26.0.
- Sync: after each release merge run `python3 tools/dev/set-min-os.py` and `tools/dev/tests/test_min_os.py` (13.5 brought 32 new targets at 15.0, 31d92d6ed), and `python3 tools/dev/set-test-simulator.py` (new for 13.5, 92c4e886f; test `tools/dev/tests/test_test_simulator.py`): every `ios_test_runner` uses `test_simulator.bzl`'s device and OS, because upstream pins its CI simulators (13.5: iPhone 17 / iOS 26.5 and one 27.0) and xctestrunner refuses a runtime that is not installed; expect conflicts at `Telegram/BUILD` (`minimum_os_version`), `.bazelrc` and `third-party/*/build-*-bazel.sh`. The Swift `-Wwarning` downgrades (`DeprecatedDeclaration`, `UselessAvailabilityCheck`) are verified by every TestFlight build since 202611152047.

### Send failures: fewer red marks, reasons in the log and the Retry menu (iOS and Mac, shared core, 2026-11-22)

- What: the red "!" (`MessageFlags.Failed`) is a final state the user clears by hand, so a transient problem must not reach it.
  (1) A send RPC (`sendMessage`, `sendMedia`, `sendMultiMedia`, forward, inline result) that fails with a negative code, a code of
  500 or more, or an engine-invented `PROTOCOL_ERROR_*` / `TL_PARSING_ERROR` / `ENGINE_SWITCHED` is sent again with the same random
  id and the already uploaded content, up to 5 tries (2, 4, 8, 16, 30 s); any other 4xx fails at once (the reference clients'
  rule). A lost file part (`FILE_PART_N_MISSING`, `FILE_PARTS_INVALID`, `FILE_ID_INVALID`) re-uploads once through the existing
  `forcedReuploadOnce` path. Paid-star messages are not repeated. (2) An upload that fails transiently starts again (new file id)
  up to 3 tries, in the same `.uploading` state, so later media in the chat keeps waiting behind it; secret chats are left out.
  (3) One `saveFilePart` that fails transiently is retried 4 times (0.5 to 4 s) by re-subscribing the same part signal (no second
  encryption transform). (4) saveFilePart requests of the multiplexed upload no longer arm the 5 s no-incoming-bytes guard
  (`needsTimeoutTimer: false` in `Download.uploadPart`); a stall fix, it never set the failed mark itself. (5) Rust bridge: a call marked
  `NetworkEngineRequestOptions.safeToRepeat` (file parts and random-id sends) is sent again for every `PROTOCOL_ERROR_ANSWER_LOST`
  with a growing delay, and any other call up to 3 times and then fails (upstream 13.2 keeps such a call waiting; our earlier rule failed every call after 3, so a delivered message was shown as failed and Retry posted it twice). (6) The
  Postbox launch expiry (unsent for 10 minutes becomes failed) runs only in the app's own process, not in the notification
  service, share or Siri extensions that open the same database. (7) Every failure line names the real reason, the engine kind
  and the network type, the Postbox expiry is logged, and the waiting-upload path now alerts like the direct one. (8) The Retry
  menu shows a second line from `sendErrorCode` ("Too many messages", "Not allowed in this chat", "Media rejected", "Not sent in
  time. Tap to retry." when no code was stored, "Could not send. Tap to retry."), plain English like the other Nanogram screens.
- Why: owner report (iPhone 17 Pro Max, iOS 27.2.1): photos often end red on mobile data and almost never on Wi-Fi. Upstream's
  fail paths needed a definitive server error, but the upload dropped the real error and had no part retry, and the Nanogram
  edec43752 rules made lost answers and empty uploads terminal.
- Where: `TelegramCore/Sources/PendingMessages/PendingSendFailurePolicy.swift` (classifier, budgets, retry operator, reason text),
  `State/PendingMessageManager.swift`, `Network/Download.swift`, `MultipartUpload.swift`, `MultiplexedRequestManager.swift`,
  `Network.swift`, `NetworkEngine.swift`, `PendingMessageUploadedContent.swift`; `MTProtoRustEngine` (`RustEngineMapping.swift`,
  `RustNetworkSession.swift`); `Postbox/Sources/Postbox.swift`; `MtProtoKit/MTRequestMessageService.m` (log line);
  `TelegramUI/Sources/ChatController.swift` (Retry menu).
- Upstream: partly (Postbox expiry and the upload/send catches are upstream code with Nanogram edits; the policy file is ours).
- Sync: keep the `pendingSendRetrying` wrap at the two `return sendMessageRequest` sites and the `retryingUpload` wraps at the two
  upload subscriptions; `PostboxImpl.init` gained `isMainProcess`. Mac port: shared core, the same code builds there; the Rust
  bridge change matters most on the Mac (Rust is its default engine).
- Not done: automatic resend of a message already marked failed, a Postbox-level `launch_expired` stamp, widening MtProtoKit's
  500-only retry to every 5xx/negative code (documented in the research, left for the logs to justify), BAD_MSG/REJECTED handling.
- Known limits (review): a text sent while an earlier message waits out a send backoff can reach the chat before it (the
  request dependency only orders requests in flight; before this change the earlier one failed instead). Uploads keep their
  order. A transient upload error restarts the whole file (new file id) up to 3 times, so a large video can cost up to three
  times its size on mobile data. Whether the server answers a repeated random id with the original message or with
  `RANDOM_ID_DUPLICATE` (500, which both engines retry without end) is not verified; the lost-answer resubmit relies on the
  former.

### Uploads: adaptive part window and first-answer limit (iOS and Mac, shared core, 2026-11-23)

- What: the number of upload parts in flight (`MultipartUploadManager.parallelParts`) is no longer fixed. `UploadPartWindow`
  (pure value type, `Network/UploadPartWindow.swift`) starts at the old 6 (parts under 512 KB) or 3 (512 KB parts) on Wi-Fi or an
  unknown network, lower on cellular (4 for 128 KB parts, 2 for bigger), grows by one for each clean fast part that started with
  the window full (Reno-style above the last decrease; not past what the measured goodput carries in 6 s), halves at most once
  per holdoff when a part is slow (over 8 s), retried, stalled or failed, and is capped at 8 parts and 1.5 MB. A flip to
  cellular lowers it; a part-size change or the big-file restart starts it over. History import (30) is untouched. A part with
  no answer after 8 s only shrinks the window; the manager never sends a part again or fails the upload by itself
  (`MultipartUploadTests.testAnUnansweredPartIsNeitherSentAgainNorFailedByTheManager`). One log line per upload (`upload end ok= parts= bytes= ms= part= win=min/max/final
  retries= stalls= fails= dec= net=a>b`) goes to the Send Report log. `pendingUploadPartRetrying` gained an optional `onRetry`.
- Why: owner sees red failed sends on cellular, almost never on Wi-Fi; a fixed window of 6 parts can hold more than a slow
  uplink answers in time, and nothing timed out a part that never got a first answer while other traffic kept the socket alive.
  Expect modest gains; the structural fix (a dedicated upload pool as in TDLib, tdesktop and Android) is not done.
- Where: `TelegramCore/Sources/Network/UploadPartWindow.swift`, `MultipartUpload.swift`,
  `PendingMessages/PendingSendFailurePolicy.swift`; tests `UploadPartWindowTests`, `MultipartUploadTests`.
- Upstream: no (Nanogram-only).
- Sync: keep `window` calls at part start, finish, failure and retry in `MultipartUploadManager`; the four `defaultPartSize`
  assignments go through `updatePartSize`. Mac: shared core, the Mac app picks this up through its core pin
  (`submodules/telegram-ios`), so bump the pin there (gitlink commit without a pathspec) and run the same tests.
- Not done: dedicated upload connection pool, resume of partial uploads, part-size adaptation, `networkDuration` samples.
- Shipped in the TestFlight builds since 202611232311. The simulator scenarios use the worst case (any attempt of 12 s or more resets the connection).

### Hardware codec capability probe (iOS, 2026-11-14)

- What: `submodules/MediaCapabilities` (new, Nanogram-only) caches hardware decode and encode answers; `internal_isHardwareAv1Supported` delegates to it. `VideoDecodePolicy.usesPassthrough` / `usesHardwareAcceleration` keep AV1 off the passthrough and VideoToolbox hwaccel paths unless hardware AV1 exists (A17 Pro, M3 and newer), in `FFMpegFileReader` and `SoftwareVideoSource`. `DecodePathLog` logs codec and hardware or software once per launch. Send Logs adds a "Media capabilities" block.
- Why: the iOS 26 floor does not make AV1 hardware universal (A12 to A16 have none); the opens must be capability gated.
- Upstream: upstream has `internal_isHardwareAv1Supported` and the unconditional open paths; the edits there are small, in `MediaPlayer` only.
- Sync: re-apply the `VideoDecodePolicy` calls at the five call sites (`FFMpegFileReader` ×2, `SoftwareVideoSource` ×3) if upstream rewrites them. `MediaPlayer/Package.swift` (Mac) must list `MediaCapabilities`.

### Glanceables: chats widget, App Intents, Live Activities (iOS, Settings > Nanogram Features, default off)
- What: a second widget kind (`Nanogram_GlanceChats`, small and Lock Screen families), App Intents with App Shortcuts and a Control Center button, and Live Activities for live location and for calls without CallKit. Names appear only while the app is unlocked and, on Lock Screen surfaces, only if "name on lock screen" allows it; counts always show.
- Where: `submodules/NanogramGlance` (pure model, policy, app-group store, intent bridge; host tests), `submodules/NanogramAppIntents`, `Telegram/WidgetKitWidget/{GlanceWidgets,GlanceControls,GlanceActivityWidget}.swift`, `submodules/TelegramUI/Sources/GlanceCoordinator.swift`, `Telegram/BUILD`.
- Upstream: no (upstream has no AppIntents or accessory families). Shared edits to keep in step on sync: `TodayViewController.swift` (`getCommonTimeline` split into `loadWidgetPeers`, `WidgetExtensionEnvironment` and `buildConfig` no longer private, three entries in `AllWidgets`), `ExperimentalUISettings` (`nanogramGlanceables`), `NanogramFeaturesController` (`.glanceables` row), `SharedAccountContext` (coordinator creation), `Telegram/BUILD` (deps, `app_intents`, `NSSupportsLiveActivities`).
- Sync: if upstream converts the widgets to AppIntents, drop our `SelectChatsIntent` in favour of theirs and keep `GlanceVisibility`; also keep `WidgetDataContext.swift` in step (`import NanogramAppIntents`, snapshot-triggered reloads).

## Enhance voice messages: Opus OSCE (LACE, NoLACE, BWE) for playback (iOS and Mac, shared core, 2026-11-15)
- What: opt-in Settings > Nanogram Features > "Enhance voice messages" (default off). When on, voice-message PLAYBACK opens the Opus decoder at complexity 7 (NoLACE; LACE at 6) with bandwidth extension. Transcription (`convertOpusToAAC`), the Notification Service extension, calls and the Watch app never use it (calls raise the decoder complexity to 5 for deep PLC only, below LACE's 6). libopus carries the OSCE code and models for everyone (about +2.35 MB, +104 KB per decoder, about +5 us per SILK frame even with the switch off; see CHANGELOG.md).
- Where: `third-party/opus/BUILD` and `build-opus-bazel.sh` (options from `shared/opus/opus-options.sh`, models pinned in `MODULE.bazel` as `opus_models_tar_gz`, fetched by `shared/opus/fetch-models.sh --archive`); `submodules/FFMpegBinding` (`FFMpegAVCodecContext.setOpusDecoderComplexity:bandwidthExtension:`); `submodules/MediaPlayer/Sources/OpusSpeechEnhancement.swift` (switch mirror, option choice) with hooks in `FFMpegMediaFrameSourceContext.swift`, `FFMpegFileReader.swift`, `SoftwareVideoSource.swift` (`SoftwareAudioSource`, only when `isPlayback`); `NanogramFeaturesSettings.voiceEnhancement`, `NanogramFeaturesController.swift` (VOICE MESSAGES section), `SharedAccountContext.swift` (mirrors the setting into `OpusSpeechEnhancement.isEnabled`); fork klaipher/FFmpeg branch `osce` (`libopusdec.c`: `osce_complexity`, `osce_bwe`, flush re-creates the decoder when BWE is on because libopus keeps the BWE history across `OPUS_RESET_STATE`).
- Upstream: no (upstream has no such setting). The hooks sit in upstream files, so an upstream sync can drop them silently: after a sync check that the three playback hooks, the `FFMpegAVCodecContext` setter and its `AVDictionary` passing in `-open`, and the `SharedAccountContext` mirror are still there (`tools/dev/tests/test_opus_osce_guards.py` checks the wiring and the Watch guards).
- Sync: keep ours. The Watch app's COpus symlinks libopus from `third-party/opus/opus` but links no `dnn/` and defines no OSCE or DEEP_PLC in its hand-written config.h (`test_opus_osce_guards.py`); keep it that way. A new libopus release needs the models hash bumped in `MODULE.bazel`, `opus-options.sh` and `shared-libraries.json` together (it lives in opus `autogen.sh`).

## Settings > Nanogram Features (iOS, 2026-11-14)
- What: a user-facing ItemList screen (Settings, after Power Saving) for Nanogram's own tweaks: in-chat search operators (`from:`, `before:`, `after:`, `date:`, `type:`; default on), a Voice messages section ("Enhance voice messages", default off, see the section above), link hygiene (strip tracking parameters when opening and copying a link, confirm t.me and tg:// links; both default off) and the user-facing switches moved out of Debug Settings (system noise suppression, advanced ducking, group noise suppression, thermal video limits, glanceables). Message text is never rewritten.
- Why: owner decision 2026-11-14 (Mercurygram feature parity, one screen per platform; developer experiments stay in Debug Settings).
- Where: `submodules/NanogramFeatures` (parser, link rules, tests), `submodules/TelegramUIPreferences/Sources/NanogramFeaturesSettings.swift`, `submodules/SettingsUI/Sources/NanogramFeaturesController.swift`, `submodules/TelegramUI/Sources/ChatSearchOperators.swift` and `ChatControllerUpdateSearch.swift`, `OpenUrl.swift` (`openExternalUrlImpl`), `TextLinkHandling.swift` (copy), PeerInfo settings list. Shared grammar and data: `docs/specs/search-operators.md`, `shared/data/link-tracking-params.txt` (nanogram-deps; the iOS copy under docs/specs is gone).
- Upstream: no. Ideas from Mercurygram (GPL-2.0), reimplemented from the behaviour, not copied. Attribution (Mercurygram Android commits): search operators 291b1c0ab, 61ed3f602, 94efecb78, 0884e7357 (MgSearchQuery); tracking-parameter strip and confirm t.me links 0ec92ad56, 38dbb8733, 197a708ae, 7c876bb07 (MgUrlCleaner and toggles).
- Sync: `updateSearch` and `openExternalUrlImpl` are small hooks; re-apply if upstream reshapes them. Copy hygiene covers the chat link menu only; the in-app browser and Instant View copy menus are not hooked.

## Mercurygram bug fixes and optimizations (iOS review, 2026-11-14)
- What: every bug-fix, security-fix and performance item of the Mercurygram analysis checked against Telegram-iOS code; table in `docs/nanogram/mercurygram-port.md`. Result: most Android items do not exist on iOS; Google DoH removal, proxy IPv6 resolving, the sound-reset and the livestream decoder guard are already in; one change, `RequestEditMessage` no longer overflows when an indefinite live location is extended.
- Secret-chat delete-for-everyone: fixed in the shared core (see the next entry); needs a test pair. Open: collapsed-community members versus type folders needs a device with communities.
- Attribution: Mercurygram Android a2d04746f (live location "until stopped"), analysis only; the fix is our own code.

## Secret chat: delete for everyone clears the peer's copy (iOS and Mac, shared core, 2026-11-14)
- What: deleting a secret chat for everyone (and ending it with history removal) now sends a clear-history service message first and turns the chat "terminated" only after `messages.discardEncryption` was requested. Before, the chat was marked terminated when the operation was queued, and a terminated chat sends no service messages, so the peer kept its history.
- Why: same bug as Mercurygram 01230d2c1 (Android), found in the iOS analysis.
- Where: `submodules/TelegramCore/Sources/TelegramEngine/Peers/RemovePeerChat.swift` (`secretChatTerminationPlan`, `queueSecretChatTermination`), `ManagedSecretChatOutgoingOperations.swift` (`requestTerminateSecretChat` sets the terminated state). Test: `SecretChatTerminationPlanTests`. The Mac app reaches it through `engine.peers.removePeerChat`, no Mac code.
- Upstream: no. Attribution: Mercurygram Android 01230d2c1 (GPL-2.0), behaviour only, our own implementation. Server relay issue bugs.telegram.org/c/27416.
- Sync: re-check if upstream touches the terminate operation or `addSecretChatOutgoingOperation`.

## On-device voice transcription and translation switches (iOS, 2026-11-14)
- What: Settings > Nanogram Features > ON-DEVICE has the on-device translation switch, OFF by default. (Until 2026-12-02 it also had "On-Device Voice Transcription", off by default, for the removed `Locale.current` Apple path; it is now its own VOICE TRANSCRIPTION section, on by default: see "Voice transcription on the device: engine choice, languages, server on request".) On-device translation: on makes message, poll and voice-transcription translation use Apple's Translation framework; the first use of a language pair shows the system download prompt; no result (model missing, prompt dismissed, unsupported pair) falls back to the server.
- Why: owner decision 2026-11-14 (spec diagnostics-and-debug-round2 section 10).
- Where: `NanogramFeaturesController.swift`, `NanogramFeaturesSettings.onDeviceTranslation`, `ExperimentalUISettings.localTranscription` (key `nanogramOnDeviceTranscription`; since 2026-12-02 read only to migrate its "on" once), `TranslateUI/ChatTranslation.swift` (`shouldTranslateOnDevice`), `TelegramCore/.../Translate.swift` (`translateTextsLocallyOrOnServer`).
- Upstream: upstream already translates on the device when the server config says `auto: system`; that rule stays when the switch is off.

## Send Report: one diagnostics button for testers
- What: Settings > Send Report (and the top of Debug Settings, the visible row below it since 2026-12-01) sends one zip with a README, device, app and media-capability details, the app, extension and notification logs, critical logs, call logs, and crash and MetricKit reports, capped at 40 MB with phone numbers and emails masked; the old fine-grained Send Logs menu stays for developers.
- Why: testers had five or more log buttons and sent partial reports; upstream has no tester diagnostics flow.
- Energy and watch (2026-11-14): the report also holds `energy/energy.txt` (kernel counters of the app process, battery, Low Power Mode, thermal; the phone's numbers are not split by any switch, the watch's are split by its feature flags) and `watch/` (the paired Apple Watch's report: its own manifest, info, energy numbers and log lines, requested over WatchConnectivity, else the last background copy). The watch has no button. Where: `submodules/EnergyNumbers`, `submodules/WatchReport`, `Telegram/WatchApp/Shared/{EnergyNumbers,WatchReportPayload}.swift` (one source for phone and watch), `Telegram/WatchApp/tgwatch Watch App/Diagnostics`, `submodules/DebugSettingsUI/Sources/{DebugEnergy,DebugReportSources}.swift`. Upstream: no. Sync: additive; the only upstream-file hook is one call in `SharedAccountContext.init`.


### Bisecting note
- Commits b1663a0b and d6d49452 reference `//submodules/MediaCapabilities` in `submodules/MediaPlayer/BUILD` and `submodules/DebugSettingsUI/BUILD` before the package exists (it arrives in e1c4b4e7), so those two commits do not build MediaPlayer or DebugSettingsUI. Skip them when bisecting.

## Review fixes: energy counters, watch reply size, link copy, from: lookups (iOS, 2026-11-14)
- What: the launch energy window starts from zero counters (`EnergyCounters.zero`) so every kernel counter is reported; the watch reply is cut to 60 KB; "Copy Link" in the chat link menu applies the tracking-parameter setting; `from:` lookups wait 0.6 s after the last keystroke and retry after 30 s; the energy report states that rates are per wall-clock minute.
- Where: `Telegram/WatchApp/Shared/{EnergyNumbers,WatchReportPayload}.swift`, `WatchReportSession.swift`, `ChatControllerOpenLinkContextMenu.swift`, `ChatSearchOperators.swift`.
- Upstream: no. Mercurygram attribution for search operators (291b1c0ab, 61ed3f602, 94efecb78, 0884e7357) and the URL cleaner (0ec92ad56, 38dbb8733, 197a708ae, 7c876bb07) is in `docs/nanogram/mercurygram-port.md`; code is our own.
- Sync: the chat link menu change is two one-line hooks.

## Server config reading fixes (iOS and Mac, shared core, 2026-11-14)

Patches to upstream bugs and one fix of our own code, found by the server-switches review.
- `SearchStickers.swift` (upstream bug): the key `"stickers_premium_by_emoji_num "` had a trailing space, so `SearchStickersConfiguration` always fell back to its defaults. Key fixed.
- `UrlHandling.swift` (upstream bug): `starref_start_param_prefixes` was read `as? String`, but the server sends an array. Now parsed by `StarRefStartParamPrefixes` (array, or a string for compatibility, default `_tgr_`).
- `ChatMessagePollBubbleContentNode.swift` (upstream inconsistency): fallback of `poll_answers_max` 20 -> 10, same as the poll composer.
- Our `CallRingTimeout` (4ff25ba7) read `call_ring_timeout_ms` from the app config; it is a `help.getConfig` field, now stored from `managedConfigurationUpdates`.

## Review fixes: on-device switches and secret-chat delete (iOS and Mac, shared core, 2026-11-14)

- Secret-chat termination: `queueSecretChatTermination` looks for a queued `.terminate` in the SecretOutgoing log first. If there is one, a second request only folds `reportSpam` into it, so Block + Delete (`terminateSecretChat` then `removePeerChat`) keeps the chat established until the flush `clearHistory` has been sent. Incoming secret messages are dropped while a terminate is queued (`secretChatTerminationQueued` in both incoming stages).
- Translation: `translateMessages(..., localOnly:)` is set from the user's switch only (not from the server's system-translator hint). With it, messages, polls and voice transcriptions fail instead of reaching the server; rich messages are left untranslated.
- Transcription: no server retry while the on-device switch is on. (Since 2026-12-02: still never automatic; the person can tap "Transcribe on Telegram Server" under the device's result.)
- Check in the build: translate a chat with polls and voice transcriptions while the download sheet is open (several Translation tasks start together; look for "Translation error" in the logs and for translateText requests, which must not appear with the switch on). If the batches cancel each other, queue the tasks per language pair.

## Store builds sell no Telegram purchases (iOS and Mac, shared core, 2026-11-14)

- `StorePurchasePolicy` (InAppPurchaseManager module) is the single switch: Premium, Stars top-ups, Premium gifts and giveaways, paid boosts and every StoreKit request are off in store builds (App Review 3.1.1). Everything the account already owns keeps working: Premium features, owned Stars, receiving and converting gifts, gift codes, physical-goods bot payments.
- `PremiumConfiguration` has two flags. `isPremiumDisabled` (server `premium_purchase_blocked` OR store policy) gates purchase and upsell entry points only. `isPremiumDisplayDisabled` (server value only, as upstream) gates everything that shows Premium status or lets a Premium account use what it has: badges, emoji statuses, Premium app icons, Premium stickers, emoji-pack tips. Store builds therefore still show other users' Premium badges. Non-Premium accounts in store builds still do not see locked Premium stickers or Premium app icons (they would lead to an upsell).
- Defining `NANOGRAM_PURCHASES_ENABLED` turns purchases back on for a non-store build.
- Check in the build: another user's Premium star shows in the chat list and the chat title; Settings > Premium shows the feature list with no subscribe button; opening a Stars top-up link shows the "can't be bought" alert; the gift sheet has no Premium options; Send Report info says `Store build: yes`; the log shows no `SKProductsRequest` at launch.

### Navigation: stalled screen changes recover, and are logged (iOS, 2026-11-21)
- What: a chat still not ready 5 s after it was pushed is shown as it is, and a tap push or pop still animating after 3 s is
  landed at its end (a finger-held swipe is never touched); each recovery is logged as `[Navigation] recovery:`. The
  navigation container also logs every stack change, the screen a push waits for, each transition's start and end, a
  `stall:` line naming the chat's missing readiness inputs, flat/split switches and, at launch, the Debug switches that
  differ from their defaults. Debug ▸ "Reset Debug Settings" puts every Debug switch back to its default and keeps the
  Nanogram Features fields stored with them (`ExperimentalUISettings.resettingDebugSwitches`). A screen shown before it was
  ready does not delay a tap back to it.
- Why: on one tester's iPhone 14 Pro (iOS 27.2.1) chats tapped in the chat list never appeared and back did nothing until
  the app was reinstalled; upstream waits for a pushed screen's `ready` and for a transition's landing with no timeout,
  so one input that never arrives freezes the stack silently. The cause was not found.
- Where: `submodules/Display/Source/Navigation/NavigationDiagnostics.swift` (`NavigationDiagnostics`, `NavigationRecovery`),
  `NavigationContainer.swift`, `NavigationController.swift`, `ViewController.navigationReadinessReport` /
  `showsWhenReadyStalls` (the chat opts in), `ChatControllerContentData.swift` and `ChatControllerLoadDisplayNode.swift`
  (readiness recorders), `DebugController.swift` (`resetDebugSettings`).
- Upstream: no.
- Sync: `NavigationContainer.swift` is fork-heavy already; keep the pending-child and transition-start hooks when merging.


### Tester log report fixes (iOS and Mac where shared core, 2026-11-26)
- What (differs from upstream):
  - MtProtoKit: `MTRequestMessageService.alwaysInitializeApi`; the backup-address getConfig is always wrapped in invokeWithLayer + initConnection (upstream sends it bare once the key remembers the environment, and the base-layer answer fails to parse).
  - TelegramCore Logger: early file lines are held until the stored Log to File setting is applied (upstream writes from launch with logToFile = true); push tokens are logged as a short prefix only. Short log: `ShortLogFilter` keeps routine MTProto/Postbox lines (also thread hole index initialisations and the Rust engine's non-main session pause/resume) out of the critlog and counts them.
  - TelegramCore: `updateLocallyDerivedData`/`storeLocallyDerivedData` skip unchanged data; the gallery stores the video position at most every 5 s (upstream 0.5 s).
  - TelegramCore: forced refreshes of a consistent cached sticker pack send its hash to `messages.getStickerSet` (upstream always 0).
  - TelegramCore: a `.sync` request queues one sync entry for recent stickers, faved stickers and saved GIFs (upstream queues two).
  - Chat open: the viewDidAppear full-peer refresh is skipped while the peer view's fetch started under 5 s ago is running or succeeded (`AccountViewTracker.refreshCachedPeerDataOnChatOpen`; upstream always forces it).
  - AppDelegate: the nightly cleanup task writes `TelegramCacheIndexTimestamp_v2` (upstream only the launch check does).
  - AccountManager: access-challenge open errors are logged with their error; wording depends on whether a migration can happen.
  - EntityKeyboard: emoji/sticker keyboard data is built on its own serial queue (upstream builds it on whatever thread delivered last, often inside a Postbox transaction).
  - TelegramAudio: audio ports are logged by type and uid tag, never by name; the route line only on change. Since 13.5 the helpers live in upstream's `AudioSessionBackend.swift` (`describeAudioPort` returns `audioPortLogLabel`; upstream's new `audioSessionOutputStateDescription` logs labels too, ffc4a9908); the deduplicated route log is only in `ManagedAudioSessionImpl` (upstream's concurrent session logs no route changes).
  - TelegramCore: our own unchanged typing activity is re-sent after 4.5 s (upstream 1 s).
  - TelegramCore: greeting/premium/all-premium `messages.getStickers` lists send the server's stored hash (item-cache collection 30; upstream 0). Since 13.5 also on the Lean sync core path (`emoticonStickerListHashes`; upstream's core path sends the ids hash).
  - Postbox: `StoryGeneralStatesTable.set` skips identical bytes like `PreferencesTable.set` (upstream rewrites every time).
  - Background tasks (fork code): drain until 2 s before expiration, expiration ends a drain, no write window without a granted task.
  - tgcalls (fork): video start bitrate floor when outgoing video turns on, in 1:1 calls on protocols 7-13 (`InstanceV2Impl`; 14.0.0's `InstanceV2CompatImpl` is upstream's file and has none); call logs redact addresses, ICE passwords and fingerprints.
- Why: tester report 2026-11-25 (0xdead10cc, log volume, redundant requests and writes, privacy of logs).
- Where: CHANGELOG.md Unreleased entry "Tester log report 2026-11-25" lists every file and commit.
- Upstream: candidates for PRs (sticker sync double entry, chat-open double fetch, backup getConfig, derived-data no-op writes).
- Sync: expect conflicts in AccountViewTracker.swift, ChatController.swift (~8209), TelegramEngineMessages.swift, UniversalVideoGalleryItem.swift, CachedStickerPack.swift/LoadedStickerPack.swift, Synchronize*Operation(s).swift, ManagedSynchronizePeerReadStates.swift, AudioSessionBackend.swift, MTRequestMessageService.m, Log.swift, EmojiPagerContentSignals.swift, ManagedAudioSession.swift, PeerInputActivityManager.swift, ManagedRecentStickers.swift, StoryStatesTable.swift.

### Postbox chat list views keep their windows exactly (iOS and Mac, shared core, 2026-12-02)
- What (differs from upstream): a chat list view's window (`ChatListViewSpaceState`) is maintained, not refilled. A half of
  a space's window knows when it holds every chat of its side, so a chat that comes in beyond its farthest row goes in
  without a query and a fill queries only a half that left a chat out. A folder decides again only for the chats a
  transaction names (`recheckMembership`, `chatListFilterChangedPeerIds`), with the same test a fill uses
  (`groupPredicate`); a contact list change rebuilds a filtered view. A view goes out only when its window changed
  (including what a fill loaded), and a transaction with nothing to load rebuilds no window. Upstream refills every space
  on every transaction (`if true || hadRemovals`) and re-sends identical views; it never decides a folder's chats again on
  a rename or a contact change (they stay as they were until the folder is reopened), puts a hidden chat back on its next
  read or message, drops from a fill a hole whose index names a hidden chat, and sends a chat its fill loaded only with
  the next change. A folder's pinned chats (the `.peers` space, from every group) are replayed chat by chat from the
  table (`replayPeersSpace`): upstream replays each group's operations in dictionary order, so a pinned chat moved
  between groups (archived, unarchived) is inserted onto its own row (the existing-index assertion in debug builds) and
  then removed, and only a chat below the lowest pinned row comes back with the refill.
- Why: the chat-list round's P1-P3 (owner decision 2026-12-02): a folder that matches fewer chats than it shows scanned
  its whole group per read and message, once per folder space.
- Where: `submodules/Postbox/Sources/ChatListViewState.swift`, `ChatListView.swift` (`MutableChatListView.replay`); the
  invariants are in `submodules/Postbox/CLAUDE.md`. Tests: `ChatListViewFillSkipTests` (random sessions against a fresh
  view and the refill-every-time mode, the flags' cases, query and rebuild counts, benchmarks).
- Upstream: no. A candidate for a PR (the staleness fixes are upstream bugs).
- Sync: every entry path into a space goes through `insert(entry:)` and decides with `groupPredicate`; anything a folder's
  filter starts to read must be named in `chatListFilterChangedPeerIds` or rebuild the view in `MutableChatListView.replay`.
  A `.peers` space never replays chat list operations one at a time (`replayPeersSpace`).
  Keep the fresh-view comparison of `testRandomTransactionsGiveTheSameViewsAsRefillingEveryTime` passing after an import.

### Postbox: write volume of 13.5's thread holes, transaction CPU time, cleanup-task reindex (iOS and Mac where shared core, 2026-12-02)
- What (differs from upstream 13.5):
  - Postbox (shared core): a comment thread nothing has read keeps no hole index. `MessageHistoryThreadHoleIndexTable.add` writes nothing for a thread whose index is not initialized when the hole is in `.everywhere` of a namespace the seed gives threads (its first read makes it one hole over every id anyway); `addHoleInEverySpace` walks only threads with an initialized index (upstream: also every thread with stored history, initializing each); `.InOrder` delivery skips a thread with neither an initialized index nor a topic record (upstream initializes it and clears the batch's range; ours starts as one hole when first read, as before 13.5). Upstream wrote a hole row and a flag per comment thread a channel reset, a too-long answer, an update batch or a For you / story store reached (4,850 on the tester's device in 14 hours, 2,943 in one transaction).
  - Postbox (shared core): the "Postbox transaction took" line also gives the thread's CPU time, `took X ms (cpu Y ms), from:`.
  - App: the background cleanup task rescans the media cache at most once in 20 hours (`CacheReindexSchedule.isDueInBackground`); the database optimization still runs every time. Upstream rescans every media message each time iOS runs the task.
- Why: owner's short log 2026-12-02 (build 202612021030): multi-second transactions, 30 MB a day from each of two hole-fill sites, 4,850 thread hole initializations; see CHANGELOG.md Unreleased.
- Upstream: no. Candidates for a PR (the thread hole writes are upstream 13.5's).
- Sync: keep the early return in `MessageHistoryThreadHoleIndexTable.add`, the initialized-only walk in `PostboxImpl.addHoleInEverySpace` and the `continue` in `storeKeepingHistoryAnchor`'s `.InOrder` branch when upstream changes them; tests `MessageHistoryAnchorTests` "…WritesNothingForAThreadNothingHasRead".

## No hidden features (App Review 5.6) (iOS, 2026-12-01)
- What: nothing in a release build is reached by a hidden route. Debug Settings is an ordinary row, "Debug Settings", at the bottom of Settings directly below "Send Report" (`PeerInfoSettingsSection.debugSettings`, row id 4 in the support section), and Settings search finds it ("debug", "Debug Settings") as well as Send Report. Upstream has no row: Debug Settings opens by tapping the tab bar 10 times (last tap on Settings), the phone-entry title 10 times, the `tg://settings/enable_log` link or the Crash Logs search result; both gestures are removed here, with the Chats-tab 10-tap crash (`preconditionFailure("debug tap")`), the data-upgrade splash long press, and the unwired share-sheet and window 10-tap plumbing. The `#all` search word, the `--ui-test` / `--delete-test-account` launch arguments, the gallery codec text, "Crash when slow", fake wallet transfers and the `NanogramStationaryLocation` / watch-flag overrides work only in DEBUG builds (the `NanogramSpeechAnalyzer` override went with the old Apple transcription path, 2026-12-02). Upstream's `.internal`-build branches (bot revenue for any bot, discount-0 Premium panels, reflector auto-benchmark, call `easyDebugAccess`) are removed, so the UI no longer depends on `is_appstore_build`. Debug Settings has a footer: "Developer diagnostics. Leave these at their defaults unless asked by support." Message widgets are a visible switch in Settings ▸ Nanogram Features ▸ Bot Widgets, off by default, and the TON wallet is compiled off (see their entries); the Apple Watch has a visible Accounts button and swipe-to-remove.
- Rule for future code: no gestures (multi-tap counters, long presses on titles or splash screens), secret search words, launch arguments or defaults-only keys that reach a screen or change behaviour in a release build; put such code under `#if DEBUG`. A developer tool goes into Debug Settings, which is visible to everyone. A feature a user can turn on gets a visible switch (Settings > Nanogram Features). A remote or compile-time "off" is fine; a hidden "on" is not. The review notes (`docs/release/store/review-notes.md`) must describe every reachable screen truthfully.
- Why: App Review rejected the build under guideline 5.6 ("features intentionally hidden during review").
- Where: `PeerInfoScreen.swift`, `PeerInfoSettingsItems.swift`, `PeerInfoScreenSettingsActions.swift`, `SettingsSearchableItems.swift` (`supportDiagnosticsSearchableItems`, `settingsSearchAllowsShowAll`), `TabBarController.swift`, `Display/ViewController.swift`, `Display/WindowContent.swift`, `TelegramRootController.swift`, `ChatListController.swift`, `AuthorizationSequencePhoneEntryController(Node).swift`, `LegacyDataImportSplash.swift`, `AppDelegate.swift`, `SharedAccountContext.swift`, `ShareController*`, `DebugController.swift`, `UniversalVideoGalleryItem.swift`, `PeerInfoData.swift`, `GlobalControlPanelsContext.swift`, `LiveLocationUpdates.swift`, `TranscriptionSupport.swift`, `LockdownMode.swift` (the `os_lockdown_mode_enabled` dlsym is macOS-only), `NanogramAppIntents/Intents.swift` (the Shortcuts error names Settings > Nanogram Features), `Telegram/WatchApp`.
- Upstream: no. Upstream keeps the 10-tap gestures, `tabBarItemDebugTapAction`, `ShareControllerParams.debugAction`, `WindowContent.debugAction` and the `.internal` branches. Unchanged on purpose: `tg://settings/enable_log` and `tg://debug/crash_reports` (links to the now visible screens), `useBetaFeatures`, the glass code in `UIViewController+Navigation.m`.
- Sync: an upstream import re-adds the deleted gestures as conflicts in `TabBarController.swift`, `ChatListController.swift`, `AuthorizationSequencePhoneEntryControllerNode.swift`, `SharePeersContainerNode.swift`, `WindowContent.swift` and `LegacyDataImportSplash.swift`: keep them deleted. Grep the import for new `debugTap`, `debugAction`, `appBuildType == .internal` and `isAppStoreBuild` UI branches. Tests: `//submodules/SettingsUI:SettingsUITests` (`SettingsSearchDebugItemsTests`), `//submodules/DebugSettingsUI:DebugSettingsUITests` (`DebugControllerEntriesTests`), `DeviceLocationManagerTests`, `HardenedMediaTests`, WatchAppTests (`LocalAudioTranscriptionTests` went with the old Apple transcription path, 2026-12-02).

## Differences recorded by the 2026-12-01 audit
Entries below were in the code and CHANGELOG.md but not here; each was checked against the code at 84398959e.

### Release code generation (iOS)
- What: release Swift builds with `-O` (upstream's `swift.opt_uses_osize` is off); C, C++ and Objective-C use ThinLTO
  (`--copt=-flto=thin`) with an incremental LTO cache in `~/.cache/telegram-ios/lto-cache`; launch order files for MtProtoKit,
  SwiftSignalKit, Postbox, TelegramCore and TelegramUI (release only).
- Why: launch and runtime speed.
- Where: `build-system/Make/Make.py` (release arguments), `Telegram/OrderFiles` (README), `Telegram/BUILD`, `tools/dev/orderfile.py`.
- Upstream: no. Sync: keep these when merging `Make.py`; regenerate the order files after large launch-path merges (last 2026-11-08).

### Toolchain, rules and library versions (iOS)
- What: Apple rules from the Bazel registry instead of upstream's submodules (rules_apple 5.4.0 with
  `build-system/patches/rules_apple-accept-any-certificate.patch`, rules_swift 4.2.2, apple_support, rules_xcodeproj); abseil as a
  module (since 13.5 at the M159 roll d9b93ccc, no module version); CMake, Ninja and Meson as external repos; libjpeg-turbo instead of mozjpeg (`third-party/libjpeg-turbo`); dav1d, libvpx and
  td at our own pins (libvpx since 13.5 at upstream's main commit 83cecfe8 with our arm64-simulator patch for iOS 26.0, not 13.5's ios7.0 variant; following a main commit instead of a tag is an open owner decision); one test simulator (`build-system/bazel-utils/test_simulator.bzl`, kept by `tools/dev/set-test-simulator.py`); xctestrunner carries only our `xctestrunner-xcresult-expected-failures.patch` (upstream 13.5's `xctestrunner-expected-failures.patch` covers less and is deleted, a165bf9a8).
- Where: `MODULE.bazel`, `.gitmodules`, `build-system/patches/`, docs/local-development.md.
- Upstream: no. Sync: `tools/dev/native/check_shared.py --side ios`; re-check the rules patches on a bump; delete upstream's xctestrunner patch again if a merge brings it back (`build-system/bazel-patches/CLAUDE.md`).

### App Info.plist and entitlements (iOS)
- What (`TelegramInfoPlist` in `Telegram/BUILD`): no `fetch` background mode and no `RemindAboutChatIntent` (both in upstream);
  added `PrivacyInfo.xcprivacy`, `NSSupportsLiveActivities` and the `INStartCallIntent` family; Nanogram alternate icons replace
  Telegram's; communication notifications for `org.klaipher.Nanogram`; the extension entitlements are in "Security hardening" and
  "Notification filtering entitlement".
- Upstream: no. Sync: keep these in the template; test `tools/dev/tests/test_background_task_identifiers.py`.

### CI
- What: upstream's `.github/workflows/build.yml` runs only by hand (`workflow_dispatch`); our `sanity.yml` (Ubuntu) runs the
  quick checks. Upstream: no.

### VoIP push and CallKit robustness (iOS)
- What: every VoIP push reports a call to CallKit, a placeholder ended at once when the push carries no usable call
  (`VoIPPushCallReport`, including iOS 26.4's `mustReport` metadata delegate); CallKit answer/end that arrives before the call
  exists is kept and applied (`CallKitPendingActions`); a CallKit refusal for unknown or unentitled reasons rings without CallKit
  (`CallKitReportFailure`); CallKit end reasons follow the termination; per-account call-back handles (`CallKitHandle`).
- Where: `submodules/TelegramCallsUI/Sources/{VoIPPushCallReport,CallKitPendingActions,CallKitReportFailure,CallKitHandle}.swift`,
  `AppDelegate.pushRegistryImpl`. Upstream: no. Sync: `AppDelegate.pushRegistryImpl` and `PresentationCallManager` CallKit actions.

### Call media gates (iOS)
- What: incoming 1:1 video is dropped in the background without Picture in Picture (`CallBackgroundVideoGate`, always on); a
  thermal governor for call video (`CallThermalGovernor`); group tile video requests (`VideoRequestPolicy`); GPU frame lease and
  a screen-share frame header.
- Where: `submodules/TelegramCallsUI/Sources/`. Upstream: no.

### Call diagnostics (shared core)
- What: short-log lines for each call: versions offered and selected, the engine with the server's custom parameters, the first
  signaling packets of each direction (length, first 12 bytes, route) and drop reasons (`CallDiagnostics`). Logging only.
- Where: `submodules/TelegramCore/Sources/State/CallDiagnostics.swift`, `CallSessionManager`, `TelegramVoip/OngoingCallContext.swift`.
- Upstream: no. Shared with the Mac through the core pin.

### Notification Service request completion and suggestions (iOS)
- What: the extension holds a process activity and pauses its databases before handing content back (`ExtensionRequestCompletion`,
  against 0xdead10cc); it donates Siri and share-sheet suggestions only as the app would (`SendMessageSuggestions`); the app always
  completes foreground presentation (`ForegroundNotificationPresentation`).
- Where: `Telegram/NotificationService/Sources/`, `AppDelegate.swift`. Upstream: no.

### Video decode and playback policies (iOS, Mac through the core where shared)
- What: H.264/HEVC renditions are preferred over AV1 without a hardware decoder (`VideoRenditionCodecPreference`), a hardware
  decoder budget (`HardwareDecoderBudget`), software decode thread caps, video pipeline recovery and read cancellation in
  `submodules/MediaPlayer`.
- Upstream: no. Sync: conflicts in `FFMpegFileReader.swift`, `SoftwareVideoSource.swift`, `ChunkMediaPlayerV2.swift`.

### Broadcast playback in TelegramVoip (13.5)
- What: since 13.5 upstream builds broadcast playback on iOS too (`BroadcastPlayback`) and compiles separate `Sources/macOS` copies on the Mac (TelegramVoip `Package.swift`), so our macOS-only guard is gone. Both copies of `GroupCallBroadcastFetcher` and `GroupCallBroadcastVideoOutput` carry c2a456874: the endpoint id is read only up to the end of its fixed C buffer, and `pipe(_:)` has no force unwrap (Mac copies: 23056edf9). `GroupCallStreamPlayer` (TelegramCallsUI, new in 13.5) scales frames on the GPU and runs its 15 Hz main-queue timer only while its video signal has subscribers (5d021b745); upstream does both for the whole stream, even with the sheet closed or the app in the background.
- Upstream: no (both are fixes upstream could take). Sync: keep the bounded read in both fetcher copies and the subscriber count in `GroupCallStreamPlayer`. Reported, not changed: `GroupCallBroadcastVideoOutput`'s 60 Hz timer with 1 ms leeway per endpoint keeps running while nothing plays.

### Postbox and SQLite resilience and write volume (shared core)
- What: a disposable SqliteValueBox never traps; FTS5 rebuilds itself on SQLITE_CORRUPT_VTAB; VACUUM can be interrupted;
  extensions do not trap on the open lock; the unread-counter reindex runs at most every 6 h (upstream: every launch; since 13.5
  upstream runs it in a deferred transaction, which now writes our 6-hour marker and is not scheduled when nothing is due,
  8b64e8b2f); StorageBox size updates are batched (10 s / 256 items) and its database opens lazily in extensions; the MediaBox
  partial-file map of a plain file is written every 16 writes with live maps for readers in the same process. 13.5's encryption at
  rest: write accounting and the live map cover encrypted media too, a synchronous read uses the live map unless the partial
  carries an encryption header, an encrypted partial saves its map on every write as upstream does (f53e6928c), and MediaPlayer's
  complete-file fast paths (`FFMpegFileReader`, `ChunkMediaPlayerDirectFetchSourceImpl`, `UniversalSoftwareVideoSource`) read
  through `MediaBoxFileReader` so they decrypt. Postbox string decode is upstream 13.5's (a stored leading U+FEFF is kept) with our
  allocation savings; `authorSignature` and `psaType` still drop it through `StrictUTF8String`.
- Where: `submodules/Postbox/Sources/SqliteValueBox.swift`, `Postbox.swift`, `StorageBox`, `MediaBox`, `MediaBoxFileContextV2Impl.swift`, `Coding.swift`. Tests: `UnreadReindexScheduleTests`, `MediaBoxMapSerializationBatchingTests`, `PostboxCodingKeyAndStringTests`.
- Upstream: partly (the crash fixes could go upstream). Sync: `SqliteValueBox.swift` and `StorageBox.swift` conflict heavily.

### App extensions (iOS)
- What: the Siri extension sets up once per process (`SiriExtensionEnvironment`) and opens a failable account manager, so with
  no databases it answers instead of crashing (since 13.5 through upstream's own fix: `getCurrentRecords` returns nil for unreadable
  state and the handler answers no accounts; our `([], nil)` fallback is gone, 6094ad4f6), and replies and donated suggestions work without Contacts access (268c99ed9);
  widgets hide text and counts while passcode-locked and batch foreground reloads; Broadcast Upload uses pooled IOSurface frames
  copied per plane with no per-frame wait (5c5e96a2a); the Share extension holds a process activity until its request ends.
- Where: `Telegram/SiriIntents/IntentHandler.swift`, `Telegram/WidgetKitWidget/TodayViewController.swift`,
  `WidgetDataContext.swift`, `Telegram/BroadcastUpload/`, `Telegram/Share/`.
- Upstream: partly. Sync: conflicts in those files; test `IntentsExtensionTests`.

### Delete dust effect (iOS)
- What: the delete animation's simulation is precomputed, follows a thermal policy and has no first-use stall
  (`DustEffect/{DustEffectSimulation,DustEffectPolicy,DustEffectLayer}.swift`, 04fb61553).
- Upstream: differs. Sync: conflicts in `DustEffectLayer.swift`.

### Chat stickers follow Power Saving (iOS)
- What: visible chat stickers re-read the loop setting live and on foreground (`Chat/StickerPlaybackPolicy`, 1db5dcc6d).
- Upstream: no.
