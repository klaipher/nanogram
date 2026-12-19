# Build and test

## Build

The app is built using Bazel via the `Make.py` wrapper. There is no selective per-module build — the only supported invocation builds the full `Telegram/Telegram` target.

**Command:**

```sh
python3 build-system/Make/Make.py --overrideXcodeVersion \
 --cacheDir ~/telegram-bazel-cache \
 build \
 --configurationPath build-system/appstore-configuration.json \
 --gitCodesigningRepository git@gitlab.com:peter-iakovlev/fastlanematch.git \
 --gitCodesigningType development --gitCodesigningUseCurrent --buildNumber=1 --configuration=debug_sim_arm64
```

Add `--continueOnError` after `build` (forwards to bazel's `--keep_going`) when verifying changes that may surface errors in many files at once — it lets the full set of errors land in one pass instead of stopping at the first failing target.

The build needs `TELEGRAM_CODESIGNING_GIT_PASSWORD` in the environment. It is set in `~/.zshrc` but Claude Code's bash tool does NOT source shell config by default. Prefix build commands with `source ~/.zshrc 2>/dev/null;` to pick it up.

**Platform hardening (2026-11-04).** (1) Every `ios_extension` in `Telegram/BUILD` has explicit entitlements built by `extension_entitlements` in `Telegram/entitlements.bzl`: the app group and the extension's own `application-identifier`, nothing else, so no extension inherits the provisioning profile's `TEAM.*` keychain group any more (the passcode shared group is the app group, which stays reachable; the wallet's private group is the main app's and now cannot be read by an extension at all). Notification Service adds only the notification filtering entitlement (`notification_service_filtering_bundle_ids`; Apple granted it to the `.NotificationService` App ID alone, so the main app keeps upstream's official-only rule) and Time Sensitive, which its profile carries; communication notifications stay on the main app alone, because the extension profiles (official Telegram's included) do not grant that key and asking for it breaks the extension's install and upload, while sender avatars work from the main app's entitlement. `tools/dev/tests/test_platform_hardening.py` pins this. (2) Apple Enhanced Security: `--//Telegram:enhancedSecurity` adds `hardened-process`, version `1`, `checked-allocations` and its `soft-mode` to the app, Notification Service and Share; `--//Telegram:enhancedSecurityRestrictions` adds `dyld-ro` and `platform-restrictions-string` 2 (no soft mode). Both default off in Bazel: the App IDs need the Enhanced Security capability in the developer portal first (App Store Connect's `capabilityType` list has no Enhanced Security value, so it cannot be enabled by API) and the profiles regenerated, otherwise signing fails. Pass them with `--bazelArguments`. `tg device` adds `--//Telegram:enhancedSecurity` when the development profiles of the app, NotificationService and Share grant `hardened-process`; `tg testflight` requires it (it stops before building if a profile lacks it) and `device_signing.py testflight` checks the exported App Store build and its distribution profiles before the upload (`TG_TF_ENHANCED_SECURITY=0` ships without; RH1). Raise the version string to `2` for guard objects after a clean soft-mode cycle. (3) `.bazelrc` compiles all C, C++ and Objective-C with `-ftrivial-auto-var-init=zero`, `_LIBCPP_HARDENING_MODE_FAST` and `-fstack-protector-strong`; libraries built by their own scripts keep their own flags. (4) Voice Calls privacy has "Show Calls in Phone Recents" (`VoiceCallSettings.showCallsInRecents`, default on, mirrored to `UserDefaults` by `CallKitPrivacy` so a cold-start VoIP push sees it): off sets `CXProviderConfiguration.includesCallsInRecents = false` and stops the Siri donations of calls (the app's outgoing one, and the Notification Service's ringing-call one via `IncomingCallCommunication.donatesCall`); that donation also waits for the same no-passcode check the message donations use.

**Native-library builds (genrules in `third-party/*` and `submodules/ffmpeg`).** The build tools are pinned external repos in
`MODULE.bazel`, extracted once and listed in each genrule's `tools`: CMake 4.5.1 (`@cmake//:cmake`, only the CLI and its
Modules/Templates), Ninja 1.13.2 (`@ninja//:ninja`), Meson 1.12.1 (`@meson//:meson.py`). Meson 1.12 needs Python 3.10 or newer, and the system Python (Xcode, tart VMs) is 3.9,
so the dav1d genrule runs `python3 meson.py` on `@meson_python`: a python-build-standalone CPython 3.13.18 pinned by sha256
(`build-system/python/meson_python.bzl`, one archive per host OS and arch, downloaded by Bazel on first use into the
repository cache). No uv, Homebrew or system Python is needed at build time; `tg doctor` checks the pins
(`tools/dev/native/check_meson_python.py`). `meson.py` is never run through its shebang. To bump the interpreter, change
`PYTHON`, `TAG` and the four sha256 values (from the release's `SHA256SUMS`) together. A genrule puts their absolute
directories at the front of `PATH`; nothing resolves a host `cmake`. The CMake-built libraries (libwebp, libjpeg-turbo,
td, yasm, flatc) use `-G Ninja` and `cmake --build . --parallel N`. Every genrule fails on an unknown
`$(TARGET_CPU)` and deletes its scratch tree (source copy, build tree, objects) once the declared outputs are copied out.
Each genrule's action key also carries `--action_env=NANOGRAM_XCODE_ID=xcode-<build>.iphoneos-<sdk build>.iphonesimulator-<sdk build>`,
which `Make.py` computes from the Xcode that `xcode-select` selects, so an Xcode or SDK update re-runs the native libraries
instead of serving stale ones from the disk cache. Project-generation builds (`Make.py generate`) carry it too. A bumped tool version changes the genrule inputs and rebuilds the libraries once.
`-DCMAKE_POLICY_VERSION_MINIMUM=3.5` is the fix if a vendored `CMakeLists.txt` stops configuring under a newer CMake.

**Release links** (with `--sandbox` they also get `--sandbox_writable_path` for the cache dir) pass `-Wl,-cache_path_lto,~/.cache/telegram-ios/lto-cache` (with `-prune_after_lto` 14 days and
`-max_relative_cache_size_lto` 5 percent), so a relink reuses the ThinLTO backend results of unchanged modules. The
linker prunes the directory itself (see `docs/cache-cleanup.md`). `.bazelrc` also turns on rules_rust pipelined compilation.
Measure all of this with `tools/dev/tg profile` (`docs/bazel-build-profiling.md`).

**Running tests.** `Make.py test` runs Bazel tests (same config + codesigning as `build`, forced `debug_sim_arm64`), iOS
and host (macOS) tests in one bazel run that builds only tests (`--build_tests_only`) and runs every one even after
another failed (`--keep_going`). Since Telegram-iOS 13.5 it takes a suite (`TEST_SUITES` in `Make.py`):

- `--suite all` (the default): every test of the workspace, `//...` minus what `.bazelignore` leaves out (vendored
  trees with Bazel files of their own, symlinked second copies of packages); wildcards skip `manual` tests. About 80
  minutes on a warm cache, 40 of them `ComposerHarnessTests`. A submodule or vendored tree that brings Bazel files that
  do not load here goes into `.bazelignore`.
- `--suite sync`: state sync's tests. Both TelegramCore targets (`TelegramCoreTests`, the old path, and
  `TelegramCoreTestsLeanSyncCore`), the Lean sync core's proofs (which every app build checks too) and `#guard`s
  (`//submodules/TelegramCore/SyncCore/...`) and the Lean runtime's tests (`//third-party/lean-runtime/...`), about 30
  minutes, mostly the two TelegramCore targets side by side. **Every change to state sync or the Lean core runs it**
  (`TelegramCore/Sources/State/`, `TelegramCore/SyncCore/`, `Tests/StateSync/`, `third-party/lean-runtime/`); no CI job
  does.

A suite runs four tests at a time (`TEST_SUITE_JOBS`): each iOS test boots a simulator of its own, and more at once
timed tests out and filled the disk. Tests tagged `exclusive` (timed checks that broke beside other tests) run alone
after the rest. `--target <label>` runs one test instead at bazel's default (a sharded test runs all its shards at
once); a pattern (`//<package>:all`, `//<package>/...`) or a repeated `--target` runs several in one bazel run, four at
a time like a suite (`tools/dev/tg test <label> <label> ...` passes each label as a `--target`; the pre-push hook runs
all of its tests that way, in batches of 8, 12 or 16 below the soft free-space floor, based on current space). `--testFilter Class` or
`Class/testMethod` narrows an `ios_unit_test` (not a sharded one, see below). E.g.:

```sh
source ~/.zshrc 2>/dev/null; python3 build-system/Make/Make.py --overrideXcodeVersion --cacheDir ~/telegram-bazel-cache \
 test --configurationPath build-system/appstore-configuration.json \
 --gitCodesigningRepository git@gitlab.com:peter-iakovlev/fastlanematch.git \
 --gitCodesigningType development --gitCodesigningUseCurrent --target //submodules/TextFormat:TextFormatTests
```

**Cached results and shards (2026-12-17).** Bazel's own test cache is on (`--cache_test_results=auto`): a test whose
inputs (its code, its dependencies, the `--test_env` and flags) did not change and that passed is not run again, a failed
test always is. `tg test --no-cache ...` (Make.py `--noCacheTestResults`) runs everything again; use it to chase a flaky
test or to prove a green run. The pre-push hook keeps the cached default, so a push that touches one package reruns only
the tests whose inputs changed. No test needed an `external` or `no-cache` tag: the tests that read the environment read
only knobs passed through bazel (`LEAN_SYNC_CORE`, `TRUTH_*`, `WORLD_*`, `MODEL_*`, `TG_PERF`, which are part of the cache
key), the "network" tests use loopback or a closed local port (`NewsTelemetryMockServerTests`, `RustEngineDrainTests`) or
only URL strings, and nothing reads the time of day for a verdict that a cache could keep stale. A new test that does
(a real network, the host's files or settings, a wall-clock date) must be tagged `external` (never cached) or `manual`.

The slow suites are split into shards that run in parallel simulators: `sharded_ios_unit_test`
(`build-system/bazel-utils/sharded_ios_unit_test.bzl`) makes one `ios_unit_test` per entry of a list, over the same test
library, using rules_apple's `test_filter` (`Class,Class/testMethod`; `-Class` skips; rules_apple 5.5 has no
`shard_count`), and a `test_suite` under the old name, so `//submodules/TelegramCore:TelegramCoreTests`,
`:TelegramCoreTestsLeanSyncCore`, `:TelegramCoreTestsOneMachine` and `//submodules/Postbox:PostboxTests` are used as before (the summary lists the shards
`..._shard1`, ...; the hook counts a sharded label as passed when all its shards passed). The lists are in
`submodules/TelegramCore/test_shards.bzl` and `submodules/Postbox/test_shards.bzl`: the first shards name their classes,
the last one skips them all. For simulator logic tests xctestrunner ignores the runner's skip_tests. The macro therefore
passes the positive class list with `-XCTestInvertScope YES` to XCTest. This means **a new test class always runs (in the last shard)** and needs no edit. Rebalance from a
fresh `test.log` (or several; per class the largest total counts):

```sh
python3 tools/dev/test_shards.py generate --tests-dir submodules/TelegramCore/Tests --var TELEGRAM_CORE_TEST_SHARDS \
  --shards 4 --log bazel-testlogs/submodules/TelegramCore/TelegramCoreTests_shard4/test.log ... --out submodules/TelegramCore/test_shards.bzl
```

`tools/dev/tests/test_test_shards.py` checks that every test class of both libraries is in exactly one shard and that the
lists are valid. After updating Xcode or the runner, pass one --log per shard in numeric order to
tools/dev/test_shards.py check to detect ignored exclusions and duplicate classes in actual XCTest logs. Deleting or renaming a class that a list names fails it until the list is regenerated. A bazel
`--test_filter` (`--testFilter`) is added to a shard's own filter instead of narrowing it, so Make.py routes exact filtered targets to their manual
unsharded bundles, including `TelegramCoreTestsLeanSyncCoreUnsharded` and `TelegramCoreTestsOneMachineUnsharded`. For example, `--target //submodules/TelegramCore:TelegramCoreTestsUnsharded --testFilter Class` (same for
`PostboxTestsUnsharded`). Each shard is its own `.xctest` bundle and simulator: more link time and disk
than one bundle, 3 to 4 shards is the sweet spot.

`Make.py build` and `test` first run `PostboxImportCheck.py` and `QuickJSImportCheck.py` (13.5: QuickJS stays inside
the widget runtime's backend, `WidgetRuntime/Sources/Engine/QuickJS/`); after a build, `ICUImportCheck.py` and
`JSCImportCheck.py` check the built `.ipa`.

An `ios_unit_test` here needs an `ios_test_runner` pinned to a real device/OS — the default runner picks an invalid
device and the test process exits 15. Every runner takes `device_type = TEST_SIMULATOR_DEVICE, os_version =
TEST_SIMULATOR_OS` from `//build-system/bazel-utils:test_simulator.bzl` (iPhone 17 / iOS 27.3, the runtime matching
the installed Xcode 27.3); update the pair there, not per BUILD file, after an Xcode update. Upstream's BUILD files pin
`"iPhone 17"` / `"26.5"` literally: after every upstream sync run `tools/dev/set-test-simulator.py` (and
`tools/dev/set-min-os.py` for `minimum_os_version`); `tools/dev/tests/test_test_simulator.py` and `test_min_os.py` fail
until they have run. The old default suite
`Tests/AllTests` (with its dangling `TgCallsTests`) is gone. What each app-side target pins, and what app code can and
cannot do in a test process: [`app-unit-tests.md`](app-unit-tests.md).

**Verification runs take minutes, and no release build only for compiler crashes** (13.5's rule). A change is verified
with the debug build and the tests, not with a local `release_sim_arm64`, `-Osize`/WMO or `release_arm64` build whose
only purpose is to catch a release-only compiler crash: the owner's combined build catches those, and a local one costs
15-25 minutes. Build release when the change is itself release-only: the framework export lists (a new extension, app
library or framework; `Telegram/CLAUDE.md`), per-module `-O` code or anything measured at release optimization (size,
timing), or a signed build for a device. Gates are sized to finish in minutes (seed counts of hundreds, not thousands;
a 20-run loop only for an ordering change), and anything that needs no iOS runs natively on the Mac. (Agents do not
build at all; see `AGENTS.md`.)

**Simulators slow down with use.** After hours of installs, test runs and recordings a simulator's input path gets
slow (every `axe` event about a second, so a scripted 60 Hz drag arrives as one move a second) while nothing on screen
looks wrong. Restart it (`xcrun simctl shutdown <udid>; xcrun simctl boot <udid>`, after checking nobody uses it)
before gesture or timing checks and whenever one `axe touch` takes more than a fraction of a second, and read a
gesture check's recorded frames, not only where the content came to rest.

**A connected device's log.** The app's log files are in the app group container, which `xcrun devicectl device copy
from` cannot read. A debug build launched with `TG_LOG_TO_CONSOLE=1` writes the app log to stdout, line-buffered
(`AppDelegate`), which `devicectl` streams:
`xcrun devicectl device process launch --console --terminate-existing --device <udid> -e '{"TG_LOG_TO_CONSOLE":"1"}'
<bundle id> > log.txt` (the bundle id of the build you installed; debug builds only).

Pure C++ units have host `cc_test`s that bypass Make.py entirely (macOS build, no codesigning):
`./build-input/bazel-9.3.3-darwin-arm64 test //submodules/TgVoipWebrtc:streaming_audio_renderer_test --test_output=all`
(likewise `:mtproto_ice_transport_test`). `//third-party/libprisma:SyntaxHighlighterTests` (added
2026-09-25) is the same kind of target outside tgcalls: it compiles only libprisma's pure-C++ core
(not `Syntaxer.mm`, which needs UIKit) plus header-only `boost_regex`, loads the real shipped
`grammars.dat` (passed via the target's `args = ["$(location libprisma/libprisma/grammars.dat)"]`), and pins the
**code-block highlighter recursion bound** — highlighting a `brightscript` block whose grammar has a
token cycle used to recurse `tokenize()`/`matchGrammar()` without limit and kill the process with a
stack overflow (a remote DoS: the block is highlighted on receipt). `SyntaxHighlighter::kMaxTokenizeDepth`
(now 32) caps it and degrades gracefully to plain text at the cap.
Since 2026-11-04 `third-party/libprisma` is the single copy both apps build (the Mac `CodeSyntax`
framework compiles these Sources and bundles this `grammars.dat`, no longer `submodules/libprisma`): it is
`desktop-app/libprisma` master 94640c6 (depth cap 32, a per-call regex-search budget of 64 searches per byte
plus 1024, thread-safe `const tokenize`, lazy pattern compile, 12 more languages than the old iOS copy) with
`TokenizeStats`/`TokenizeLimits` added so the host test can assert the bounds. Since the shared-libraries work it is the
klaipher/libprisma submodule (`third-party/libprisma/libprisma`, branch `nanogram`, also Android's source); refresh it there, not here. They follow a plain `CHECK_TRUE` + `main()` pattern, are listed
explicitly in `submodules/TgVoipWebrtc/BUILD` (group sources are not globbed), and must be added to the
`exclude:` list in `tgcalls/Package.swift` so SwiftPM does not compile their `main()`. The first run compiles
WebRTC for the host (~2.5 min); later runs take seconds. Note the binary is version-stamped and
arch-suffixed (`bazel-9.3.1-darwin-arm64` since 2026-09-14, moved to 9.3.2 in the build-system modernization and to 9.3.3 on 2026-12-06, was `bazel-8.4.2-darwin-arm64`), not the
bare `bazel-8.4.2` the tgcalls CLAUDE.md names; `versions.json` is the single pin.

`//submodules/MetalEngine:MetalPipelineCacheTests` (added 2026-10-01) is the first host `swift_test`, run
the same way (`… bazel-9.3.3-darwin-arm64 test //submodules/MetalEngine:MetalPipelineCacheTests`; one test
via `--test_filter=MetalPipelineCacheTests/<name>`, comma lists are not supported). It compiles only
`MetalPipelineCache.swift` + `MetalBinaryArchiveSerialization.swift` and runs on the Mac's GPU, because
the simulator has no binary archives (serializing fails an assertion there). It pins an **Apple bug**: a
`MTLBinaryArchive.serialize(to:)` whose final file move fails does not throw — Metal frees the error on
the compiler's reply thread and the caller crashes retaining it (device crash on iOS 26.3, reproduced on
macOS 27). `MetalBinaryArchiveSerialization` hooks that one `NSFileManager` call to keep the error alive;
the target sets `NSZombieEnabled` so a regression fails deterministically.

`//submodules/UrlWhitelist:UrlWhitelistTests` (added 2026-10-06) is a host `swift_test` like
`MTProtoRustEngineMappingTests`, run the same way. It pins `externalUrlWithLoginPart`, the check that
makes opening a link with a login part in front of its host ask first: in
`https://telegram.org∕test∕@evil.org` the `∕` (U+2215) is not a slash, so `telegram.org∕test∕` is a user
name and the link opens evil.org. The check runs in the external-URL opener (`openExternalUrlImpl`),
which every external link leaves through, including the openers that never ask about anything (admin
log, Instant View), and its parse is the opener's own (`canonicalExternalUrl`, now in `UrlWhitelist`).
The prompts in `openUserGeneratedUrl` and `TextLinkHandling` also flag such links. Every prompt, and
the title of every long-press link menu (`displayUrlRevealingLoginPart`; Copy still copies the link as
written), shows the address without the login part, and accepting a prompt records the address
(`noteLoginPartConfirmed`) so the opener does not ask a second time. The check stays out of `parseUrl`,
whose `concealed` flag also makes the shared-links list title a link with its whole address instead of
its host.

**Host tests that Telegram-iOS 13.5 added**, run the same way (`./build-input/bazel-9.3.3-darwin-arm64 test <label>`;
`Make.py test --suite all` runs them too). C++ (`cc_test`) in `//submodules/TgVoipWebrtc`: the broadcast audio core
`:broadcast_audio_core_test`, `:mtproto_dtls_transport_test`, AV1 (`:svt_av1_encoder_test`, `:av1_round_trip_test`,
`:av1_videotoolbox_decoder_test`, `:av1_platform_factories_test`, `:av1_send_codec_test`,
`:av1_encoder_fallback_test`), the 1:1 call's `:video_stats_log_test`, the debug playout recording's
`:call_playout_recorder_test` (`TG_CALL_PLAYOUT_WAV=1`), the camera capturer's `:camera_frame_rotation_test`, group
AV1 (`:group_video_payload_types_test`, `:av1_top_stream_encoder_test`, `:av1_top_layer_factory_test`,
`:group_av1_decision_test`) and Opus DRED in group calls (`:group_opus_dred_test`, `:group_opus_dred_unavailable_test`,
against a build without DRED); `//third-party/svt-av1:svt_av1_api_test`; `//third-party/opus:opus_dred_smoke_test`,
`//third-party/webrtc:opus_dred_encoder_test`, `:opus_dred_decoder_test`, `:neteq_dred_test` (libopus has DRED with its
neural weights built in, which the smoke test, `opus_dred_encoder_test` and `group_opus_dred_test` check; the others
still read Telegram's blob from `//third-party/opus:opus_dnn_weights` to show it is ignored; the quality report is
`bazel run //third-party/webrtc:opus_dred_quality`). Swift (`swift_test`): `//submodules/MosaicLayout:MosaicLayoutTests`
(the album mosaic), `//submodules/TelegramUI/Components/Chat/ChatInputDictationEngine:ChatInputDictationEngineTests`
(tinyasr and tinylid with their real models), `//submodules/TelegramUI/Components/StreamingTextReveal:StreamingTextRevealTests`,
`//Tests/WatchAppModel:WatchAppModelTests` (the watch app's message model, `Telegram/CLAUDE.md`),
`//submodules/TelegramUI/Components/ChatList/ChatListV2Model:ChatListV2ModelTests`,
`//submodules/TelegramUI/Components/MediaEditor/StoryCaptionsModel:StoryCaptionsModelTests`,
`//submodules/TelegramAudio:AudioSessionConcurrencyPolicyTests`. The Lean core's and runtime's tests are in
`--suite sync` (above); `build-system/lean/tests/` and `tools/launch_sync_timeline_test.py` are plain Python.

**App-side `ios_unit_test` targets that 13.5 added** (each via `--target`): `//submodules/TelegramVoip:TelegramVoipTests`,
`//Telegram:IntentsExtensionTests`, `//Telegram:WidgetExtensionTests`,
`//submodules/TelegramUI/Components/Chat/ChatMessageTextBubbleContentNode:ChatMessageTextBubbleContentNodeTests`,
`//submodules/TelegramUI/Components/PeerInfo/ProfileModel:ProfileModelTests`,
`//submodules/TelegramUI/Components/PeerInfo/ProfileMotion:ProfileMotionTests`, `//submodules/GalleryUI:GalleryUITests`,
`//submodules/SearchBarNode:SearchBarNodeTests`, `//submodules/AttachmentUI:AttachmentUITests`,
`//submodules/WebUI:WebUITests`, `//submodules/UrlHandling:UrlHandlingTests`,
`//submodules/ListSectionHeaderNode:ListSectionHeaderNodeTests`, `//submodules/ShareItems:ShareItemsTests`,
`//submodules/ContactListUI:ContactListUITests`, `//submodules/PeerInfoUI:PeerInfoUITests`,
`//submodules/TelegramUI/Components/ContextControllerImpl:ContextControllerImplTests`,
`//submodules/ItemListPeerActionItem:ItemListPeerActionItemTests`,
`//submodules/TelegramUI/Components/Chat/ChatEmptyNode:ChatEmptyNodeTests`,
`//submodules/TelegramUI/Components/Chat/ChatHistoryListViewBackend:ChatHistoryListViewBackendTests`,
`//submodules/TelegramUI/Components/Stories/StoryContainerScreen:StoryContainerScreenTests`,
`//submodules/TelegramUI/Components/PeerAllowedReactionsScreen:PeerAllowedReactionsScreenTests`,
`//submodules/TelegramUI/Components/PeerInfo/PeerInfoRatingComponent:PeerInfoRatingComponentTests`,
`//submodules/TelegramUI/Components/MediaGrid:MediaGridAccessibilityTests`, `//submodules/SparseItemGrid:SparseItemGridTests`,
`//submodules/TelegramUI/Components/DCTMultiAnimationRendererImpl:DCTMultiAnimationRendererImplTests`,
`//submodules/TelegramUI/Components/TextProcessingScreen:TextProcessingScreenTests`,
`//submodules/TelegramUI/Components/ShareScreen:ShareScreenTests`,
`//submodules/TelegramUI/Components/Chat/ChatCompanion:ChatCompanionTests`,
`//submodules/TelegramUI/Components/GlassBackgroundComponent:GlassBackgroundComponentTests`,
`//submodules/TelegramUI/Components/Chat/ChatSideListPanel:ChatSideListPanelTests`,
`//submodules/TelegramUI/Components/PeerInfo/AccountPeerContextItem:AccountPeerContextItemTests`,
`//submodules/TelegramUI/Components/Stories/StoryFooterPanelComponent:StoryFooterPanelComponentTests`,
`//submodules/TelegramUI/Components/MediaScrubberComponent:MediaScrubberComponentTests`,
`//submodules/TelegramUI/Components/ChatList/ChatListV2ListHost:ChatListV2ListHostTests`,
`//submodules/TelegramUI/Components/MotionBake:MotionBakeTests`,
`//submodules/TelegramUI/Components/ListViewItemCoreListHost:ListViewItemCoreListHostTests`.
