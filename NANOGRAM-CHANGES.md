# How Nanogram for iOS differs from Telegram-iOS

Upstream: https://github.com/TelegramMessenger/Telegram-iOS, imported as one snapshot commit per `release-*` tag on the
branch `upstream` (now `release-13.5`, 91a390571; merged into `sync/13.5` as d1da73746). Ours: `main` (1345 commits ahead
of the 13.5 import on `sync/13.5`, 2026-12-02; most of the file count is the history-free import layout and generated files). Format: [docs/fork-records.md](docs/fork-records.md).
History of builds: [CHANGELOG.md](CHANGELOG.md). Last checked against `git diff upstream..main --stat`: 2026-11-05; claims re-verified against the code at 84398959e by an area-by-area audit on 2026-12-01 (stale and wrong claims corrected, undocumented differences added below). Updated for the 13.5 merge on 2026-12-02 from the merge's resolver, reviewer and follow-up reports (entries marked "13.5"; see "Differences added or changed by the 13.5 merge").

This file is a first version assembled from docs/local-development.md, CHANGELOG.md and the former CLAUDE.md. Entries
marked (check) were not re-verified against the code; correct them on the next change in that area.

### Session retry ownership
- The delegate stores the retry until protected data becomes available. Keep
  the retry and the completion it carries independent of the delegate lifetime.

### CallKit region checks
- Keep the region decision in the simulator test build so the device-only
  branch cannot hide a Foundation API mismatch. Check both SDKs after changes.

### Sync test coverage
- Give the OneMachine suite the same four class filters as the other sync modes.
  Compare the complete list of executed test names before and after sharding.
  Keep both environment settings on the manual target used by --testFilter.

### Hosted display tests
- Run navigation put-back tests in DisplayAccessibilityTestHost with a real application
  scene. A missing scene fails setup. Keep the hostless tests independent.

### Media access, clock failures and diagnostics
- Preserve the existing lockState.json identity format and fail closed for invalid
  elapsed times with autolock enabled. Keep app and widget schedules consistent.
- Check Core Video access before touching frame bytes. Match lock flags and release
  buffers before publishing or encoding. Check both chroma planes in camera and call
  kernels. Preserve simulator vImage ownership across failures.
- Keep low-bit PNGs at their bundle root without running the eight-bit optimizer.
  In the iOS-only OpenSubdiv copy, the ring size remains checked in debug builds.
- Keep the compiler gate on normal device, simulator and watch paths. Recheck
  source-specific reviews on every dependency change. Run Metal guards for shader
  edits and preserve the free-space checks between test groups. Keep only the
  local incremental state below the soft floor to avoid retaining deleted bundles.

### Animated stickers and Story caption audio
- Track klaipher/tlottie at 58e8275 on all platforms and check its published pin.
  Compare raster output and peak allocations when updating the renderer.
- The caption reader task owns AVAssetReader cancellation, including when the
  subscriber disposes of a read while the next sample is pending.

### SwiftTL input progress
- Repeated parsing in the schema generator requires a collection input and checks the
  remaining bounds after the separator. Exercise empty matches, separator-only progress
  and multibyte substrings on updates (bcd22819a).

### Scene and media integration
- Keep date wheels local to their host theme. The date, message, call and timer pickers must
  work without a UILabel hook or private color key (92501afba). Verify dark media sheets
  and light and dark chat themes. The native text color follows UIKit contrast.
- Recheck text input selectors and active-scene orientation after merging upstream (dfa56456e).
  The app target uses NWPathMonitor. The shared package can still supply LegacyReachability
  on older deployment targets (9bb390871).
- Timeline durations come from loaded metadata and the current AVPlayerItem. Replacing
  a clip cancels pending work. Keep generator ownership per subscription and use the
  window display scale when sizing its frames (e72bf9f44, 7e8020bea).

### Native and shared runtime checks
- Keep the camera preview connection on its session queue. Check the modern rotation
  coordinator and the older preview-layer observer, including reconnects. See 39763c360
  and 7e68c1801. Do not infer a street or state by parsing localized address text.
- Formula glyphs come from the bundled file directly (26ef29ba6). Verify the stored
  data with InstantPage tests and the font cache guard. Test the single-file ZIP path
  with a link, a directory and a regular file, and recheck byte-count limits (4bcf1668f).
- The compiler and the app share the same original FlatBuffers field IDs and JSON names.
  Only the temporary Swift generator input adapts historic field spelling. Preserve
  strict checking for new fields (684084fc2). Keep queue identity and preference keys
  independent across callers (cb497d0b5).
- The disabled sales manager never enters StoreKit in the shipping store variant.
  Recheck outstanding transactions, sign-in and existing entitlements if the sales
  policy ever changes (3139a6c80).

### Single-entry archive contract
- Extract only a matching regular file into a new destination. A missing entry, existing
  destination or failed checksum must not report success. Rerun test_zip_extraction.py
  after updating SSZipArchive (0f5f61a63).

### Clocked video, camera and editor lifetimes
- Photo and protected video loaders use EngineMediaResource.FileReader and readFile(atPath:complete:)
  at the module boundary (392664c84). Check MediaFileDataReadingTests, VideoReadRangeTests
  and PostboxImportCheck after an upstream merge.
- Keep the player's audio timebase and enqueue through its layer's sample buffer renderer.
  A late frame source resumes polling and detaching it invalidates the wakeup (d479ac59c).
  A generation token prevents reuse after the free layer pool is cleared (d1bc751ec).
- Stage avatars, sticker frames and media segments under cancellable lifetimes. A failed copy
  cannot become an editor input. An invalid segment cannot leave an empty conversion running
  (e3f9446af, bcaefe870, 2e74bba49). Recording and call tone requests cancel on replacement
  (205c43ed0). PhotoKit image request IDs are cancelled with PHImageManager (96ee5f1d8).
- When syncing, run MediaPlayerNodeDeliveryTests, SuggestedAvatarClipTests, VideoSourceTests,
  MediaSourceLoadingTests and PresentationCallToneDataTests. Check recording start latency
  and pause/resume, rotating the camera, HDR previews and a mixed photo/video collage.

### Input menus, capture observation and location sharing
- On iOS 26 and later, use the owner's edit-menu interaction, without global text hooks
  (a90b01fc4, 2da4b1abf). Observe recording for the presenting controller in both Debug
  and Release. Filter repeated screenshot notifications separately per observer (edf2ed29b).
- Keep street-level geocoding where the current map representation lacks structured street
  and state fields. Coordinate-only requests use MapKit (48a835516). URL query values decode
  once and preserve malformed percent escapes (c3aae7063, cf1055412).
- When syncing, run TextInputMenuTests, ScreenCaptureDetectionTests, CoordinateGeocodingTests
  and ShareLocationQueryTests. Verify VoiceOver, custom paste, detached windows and capture
  on an iPhone. Login diagnostics keep the existing unavailable network code (d4322c064).

### Live frame delivery, GIF registration and editor audio
- Call conversion checks plane lengths, stride, chroma rounding, destination dimensions
  and the libyuv return value. The display-layer stream path uses the same bounded pool
  policy as the Metal path, one pending frame and ImmediateVideoRenderer. Keep the iOS 26
  renderer fallback while the receiver API requires iOS 27 (36d8e8696, 93563a580).
- Each GIF tile registration owns its decoder lifetime. Apply thumbnail generations in order
  before updating NSCache, and stop idle display callbacks after draining queued frames
  (a86f5a167).
- MediaEditor coalesces gain changes for the first real audio track, preserves user mute,
  and cancels replacement requests. A waveform uses one UInt16 magnitude per PCM block,
  preserving the magnitude of Int16.min (d059666ed, 1459d0780). Video stickers use the same
  30 fps ceiling as other capture modes without reading the source frame rate (ba50b02d7).
- When syncing, run CallI420FrameTests, CallFrameDeliveryTests, ImmediateVideoRendererTests,
  GifTargetStateTests, GifThumbnailCacheTests, EditorWaveformTests, EditorPlaybackMixTests
  and tools/dev/source-guards/test_camera_recording.py. Check PiP after backgrounding,
  rapid GIF reuse, muted collage playback and waveform replacement on a device.

### Local follow-up after 1440
- What: use view or window scale, load media asynchronously, validate imported files, refresh
  biometric state and handle missing camera frames. End obsolete placeholder work and only
  request full GIFs in the viewport. Do not present a late handoff for an ended call.
- Why: avoid blocking UI work, stale authentication data and retaining cancelled render output.
  Device traces showed a delayed incoming update and 696 additional 25,600-byte bitmaps.
- Where: Display, MediaEditor, LocalAuth and NotificationSoundSelectionUI (40a085ee8, 08ec6321d,
  7319767cd, 696c0cc5e), LegacyComponents (d5e8de2a2), EntityKeyboard (7ba8e135f, 27972b4dc, f33b1eaf8)
  and TelegramCallsUI (48cd10ab8).
- Upstream: partly. OS floors, call management and the sticker pipeline differ.
- Sync: run DisplayTests, MediaEditorTests, MediaEditorScreenTests, NotificationSoundSelectionUITests,
  EntityKeyboardTests, TelegramCallsUITests and the source guards. Recheck biometric enrollment,
  the first incoming call after a cold start and actual device memory after closing the emoji panel.
### Shared HTTP completion ownership
- What: one owner takes the subscriber for each HTTP data or download task. Disposing a signal
  clears the pending recipient before cancelling its task.
- Why: URLSession replies can race disposal. Sending the subscriber to several concurrent contexts
  leaves callback lifetime implicit and triggers Swift concurrency diagnostics.
- Where: TelegramCore/Sources/Network/FetchHttpResource.swift (90e43999d).
- Upstream: partly. The staged direct download and response checks are fork-specific.
- Sync: run HttpMediaResponseTests, including the 128-way handoff test, and check strict concurrency
  diagnostics for the URLSession closures.

### Effective debug controls and immediate video presentation
- What: show only active camera, renderer and account overrides. Use a shared video receiver for
  immediate PiP and GIF samples and load share metadata asynchronously.
- Why: avoid switches without an effect and stale decoder state. Close HTTP errors during retries.
- Where: DebugSettingsUI (319f32c7f), ImmediateVideoRendering and ShareItems (15f6fc9e2),
  pinned folder ID validation and TestFlight response handling (19aa99f63).
- Upstream: partly. Nanogram has additional controls and a different minimum OS.
- Sync: run DebugSettingsUITests, ImmediateVideoRenderingTests, ShareItemsTests and test_tf_notes.

### Order of pinned dialogs, media presentation and cache failures
- What: check pinned operation ownership at commit time. Keep original URL escapes. Propagate empty
  preview results and retry on the next request. Preserve GIF timing, separate chroma planes and the
  lifetime of temporary animation files. Select the AVFoundation receiver on iOS 27 with a 26 fallback.
- Why: stale replies could undo a drag. Re-encoding broke signed URLs. An empty result could leave
  waiters hanging. The old video path discarded a chroma component or shortened the last GIF frame.
- Where: TelegramCore and Postbox (1d9713767, d9a499145), PhotoResources and TelegramUI (37fbb99ae,
  ee8f9af8b), LegacyComponents, ChatMediaSend and GifVideoLayer (98816474c), CallScreen (25e0cf16d).
- Upstream: partly. The sync loop and deployment floor differ. The GIF duration and Metal fixes are portable.
- Sync: run OutboxFixesTests, HttpMediaResponseTests, TGGifConverterTests, ImmediateVideoRendererTests,
  DCTAnimationCacheFailureTests, CachedMediaPreviewTests and the call shader checks. Keep the per-site
  lint reviews tied to the pushed revision (bc5da1d31).

### Preview preparation and quality gates

- PhotoResources and TelegramUI (a4c9e265b) downsample before drawing and allow first-frame
  generation to be cancelled. ChatListUI compares both presence values and checks search subscriber
  identity. Upstream candidates.
- Developer tooling (e8133498c) adds tg quality and tg api-audit, narrow review fingerprints and
  offline pre-push checks. Mac consumes these tools from its core pin. Fork-specific.

### Transfers, calls and media (December 18)

- TelegramCore (bff779fa3) validates HTTP media status and length, stages file downloads, suppresses
  cancelled queued requests and preserves completed ranges across compatible reference refreshes.
- CallScreen and TelegramCallsUI (7dc1579ec) retain Metal mappings until completion and coalesce
  work on live frames. The broadcast backdrop has a byte budget independent of the main player.
- The Photos paths and MediaEditor (0bcbc5b53) use public resource size, a bounded local probe and
  read-only buffers with GPU lifetime protection. Upstream candidates for the corresponding features.

### Direct CPU sticker frames (0821bb926)

- AnimatedStickerNode applies the existing pool to small direct BGRA frames as well as cached YUVA.
  Typed vImage buffers crop row padding and premultiply when requested. Tinted and larger direct
  frames preserve their image path. The direct frame counter is a subset of total surface frames.
  This extends Nanogram's surface pool and memory diagnostics. Device retention remains to be measured.

### Animation cache cancellation and profile gift symbols

- DCTAnimationCacheImpl (88cb918e6) shares one atomic request state with the preview writer and
  rechecks it before work, before fetching and on delivery. A failed conversion still reports its final
  result. Unfinished files are unlinked on a worker queue. AnimationCache, LottieAnimationCache,
  EmojiTextAttachmentView and VideoAnimationCache skip obsolete decoder work and handle the first
  valid path or terminal fetch error exactly once. Upstream candidate for the animation cache.
- MultiAnimationRenderer (b6633eae4) preserves the final flag in both renderer implementations with a
  compatibility overload. ProfileScreen shares in-flight symbol requests and retains the latest 64
  completed atlases by insertion order. Queued listeners receive the final result. Active views keep
  their textures independently. Upstream candidate for profile gifts.

### iOS emoji pager and device diagnostics (582c05a68)

- EntityKeyboard defers a pager tile’s full animation load while its preview suffices and playback is
  disabled or the pane lacks focus. EmojiAnimationLoad runs the pending subscription once. Templates,
  badges, failed previews and reaction hand-offs still get a renderer. Upstream candidate for the pager.
- TelegramUniversalVideoContent combines the native source and player status before reporting HLS
  playback and waits. A muted background player can report playing with a stopped clock. The native
  HLS integration and its telemetry are fork-specific.
- DCTMultiAnimationRendererImpl and AppDelegate distinguish YUVA frames from image-only frames in
  memory reports. Background site summaries start at ~256 live buffers from one allocation site.
  The heavier layer inspection still requires ~512. Fork-specific diagnostics.

### CPU sticker IOSurface lifetime

SoftwareFrameSurfacePool keeps free BGRA surfaces separately from the pixel buffer wrapper used to write and
show each frame. Reuse requires a free, unreserved surface that is neither shown nor in use, including after
detaching a window. Keep SoftwareAnimationSurfaceTests.testRealPoolReusesUnpresentedFramesWithoutIgnoringServerUse
and testRealPoolRefusesBusySurfacesAndRecoversWhenReleased when merging upstream renderer changes.

### History, News and upload review

ManagedCloudChatRemoveMessagesOperations renews cleared ranges for acknowledged whole histories.
FeedEventReporter checks the News switch after peer resolution. MultipartUpload treats large hints as estimates,
and StreamingUploadPolicy accounts for trimmed and bouncing exports. Keep the late-page, switch-off and
overestimate cases in OutboxFixesTests, FeedEventReporterTests and MultipartUploadTests when syncing.

### Per-connection WAL policy

SqliteValueBox uses an immutable 6,000-frame default. Only the internal comparison test injects another threshold.
Keep the accounting estimator and the SQLite hook on the same value. Run SqliteValueBoxConnectionTests after merges.

### Late history pages after restart

The successful cloud-delete reply renews the in-memory deletion guard before the durable outbox entry goes away.
Keep Transaction.confirmMessageDeletions in the account and channel success paths in
ManagedCloudChatRemoveMessagesOperations. Run OutboxFixesTests after merging an upstream change to those paths.

### Test caching and parallel execution

Make.py uses Bazel’s automatic test cache. TelegramCore and Postbox share the sharded_ios_unit_test macro.
Check tools/dev/tests/test_test_shards.py and verify actual XCTest logs after runner updates. The last shard
uses XCTestInvertScope because simulator logic tests ignore xctestrunner's skip_tests. The production
MessageCounterClock uses the original timers. Tests can advance it deterministically.

### Uploads: 4 MB window, shared byte budget, small chat videos stream during export (iOS and Mac, shared core, 2026-12-17)

- What: `UploadPartWindow.Config.byteBudget` 4 MB and `goodputHorizon` up to 1.6 s (were 1.5 MB, 6 s); 512 KiB parts also use the shortest clean part duration plus 400 ms as a cap. New process-wide
  `UploadByteBudget` (6 MB) gating every part a `MultipartUploadManager` starts (one part per upload always allowed);
  `StreamingUploadPolicy` lets a chat video whose export estimate is 8 MB or less upload while it is written (upstream 13.2
  waits for 10 MB); `checkState` restarts a growing file as a big file under a new id the moment it passes 10 MB.
- Why: 512 KB parts capped at 3 in flight, which under-used fast uplinks; an album's windows must not multiply part buffers.
- Where: `TelegramCore/Sources/Network/UploadPartWindow.swift`, `UploadByteBudget.swift`, `StreamingUploadPolicy.swift`,
  `MultipartUpload.swift`; `FetchVideoMediaResource.swift`. Tests `UploadPartWindowTests`, `UploadByteBudgetTests`,
  `MultipartUploadTests`.
- Upstream: no (the 10 MB streaming gate in `FetchVideoMediaResource` is upstream 13.2; ours replaces it).
- Sync: on an upstream merge keep the `streamingVideoMinimumSize` call at both re-encode sites and the `reserveBytes`/
  release points in `MultipartUploadManager`. Mac: shared core, bump the pin.

### Viewing and scrolling performance (iOS, 2026-12-17)

Native video gallery pages create the scrub-preview decoder (`UniversalSoftwareVideoSource`) lazily on the first scrub; the
gallery scrubber's display link pauses while the controls are hidden (`MediaPlayerScrubbingNode.isProgressAnimationSuspended`);
image text recognition runs only on the central page at full quality; round videos with an empty visible rect no longer decode;
web-file and media-grid previews decode at the pixels they draw (`ImageDecodeSizing`).

### Sticker/GIF render review round 3 (iOS, 2026-12-17)

- The stickers' and emoji's own half-rate saving (Low Power Mode, thermal pressure, two cores) follows the Power Saving slider: "Off" keeps the full rate (`AnimationFrameHalvingPolicy`; upstream has no such halving).
- The shared display link's `.fps(n)` gate counts real refresh target times, not nominal durations; GIF tiles judge frames on the tick's target timestamp (upstream's GIF tiles and link are untouched by this).
- Stickers whose frames depend on the one before keep their speed on slow links (one extra decoded frame per tick at most); video stickers skip for free once their frame cache is complete; the display-link clock asks for 30 Hz up to 30 fps and 60 Hz above (never 15 Hz, removed in 2ec25c972: the link does not run below 30 Hz and 15 only made halved 20/24/25 fps stickers alternate between short and long intervals) and leaves refreshes with nothing due alone.

### r1215 second fix round (iOS, 2026-12-16)

- **Metal sticker renderer** (`AnimationCompression`, `MetalImageView`, `CompressedAnimationRenderer`): optional IOSurface output with a surface pool, off-main per-tick batched encoding (one command buffer and one main hop per tick) and Int16 DCT coefficient planes; off by default until a device comparison. Upstream draws every sticker with the CPU renderer.
- Power Saving's system trigger is the thermal state and Low Power Mode; iOS 27's reduced-resource-usage preference is logged, not acted on (upstream has neither: battery only).
- Sticker/emoji keyboard panels follow `energyUsageSettingsUpdates` (upstream reads the settings only on update).
- `contacts.getStatuses` once per 2 minutes from every trigger (upstream: the launch path has no window).
- Featured sticker/emoji lists: one shared Postbox view per account (upstream: one per subscriber).
- Nanogram Features > Video Call Codec: Save Battery stops sending AV1 (upstream: power policy only).
- Store build: TON-staked dice off; Premium intro/demo/limit screens replaced by a neutral note; no speed-up Premium toast (upstream shows them, with purchases). The note is shown by the screens themselves (`PremiumUI/Sources/PremiumStoreNote.swift`, `suppressForStorePremiumNote`, one marked hook line at the end of the init of `PremiumIntroScreen`, `PremiumDemoScreen`, `PremiumLimitScreen`, `PremiumLimitsListScreen`; the `ViewControllerComponentContainer` hook `suppressContent(onAppear:)` keeps their component from ever being hosted), so a screen constructed directly gets it too; Settings search offers the Premium rows to Premium users only. Sync: keep those hook lines when taking upstream's screens.
- Store build: bot widgets never run (`MessageWidgetLocalSettings.widgetsRun(allowedByBuild:)`, `StorePurchasePolicy.runsBotWidgets`), the Bot Widgets section is left out of Nanogram Features, and a widget message shows "Bot widgets are not supported in Nanogram." (upstream: on by default). Every iOS build is a store build (nothing defines `NANOGRAM_PURCHASES_ENABLED`), so no iOS build has the switch; the policy type keeps the flag for a build someone compiles with it. Settings search offers no Bot Widgets row where the screen has none. Sync: read the stored switch only through `widgetsRun(allowedByBuild:)`.
- `OutboxSendDelay` makes the 2 s draft/pinned-chat outbox delay a tunable for tests (same 2 s in the app).
- `ASCGImageBuffer` keeps sampled allocation sites for the memory log (diagnostics only).

### r1215 first fix round: how the app differs from upstream after it (iOS; shared core parts also on the Mac, 2026-12-15)

#### Contacts: one presence request at launch (2026-12-16)
- What: `ContactSyncManager.beginSync` stamps `lastContactPresencesRequestTimestamp` when it queues the launch `.updatePresences`, so the first significant state update does not queue a second `contacts.getStatuses` seconds later (iPhone log of 202612160518: the second got `FLOOD_WAIT_53`).
- Where: `submodules/TelegramCore/Sources/State/ContactSyncManager.swift` (596e310bf). Shared core, also the Mac.
- Upstream: no (upstream sends two at launch). Sync: keep the stamp when merging this file.

#### Launch: concurrent `account.getPassword` share one request (2026-12-16)
- What: `twoStepVerificationConfiguration` (the "is a password set" read of Settings and the profile) goes through `_internal_sharedPasswordRequest`, which joins identical in-flight reads per `Network` (no caching, `InFlightReadSharer` over `RequestCoalescer` with lifetime 0). `twoStepAuthData` stays unshared: its SRP parameters are single-use. iPhone log of 202612160518: three at launch, one `FLOOD_WAIT_10`.
- Where: `TelegramEngine/Auth/TwoStepVerification.swift`, `Utils/InFlightReadSharer.swift`. Shared core, also the Mac.
- Upstream: no (upstream sends one per caller). Sync: keep the shared request in `_internal_twoStepVerificationConfiguration` when merging; never share `_internal_twoStepAuthData` (single-use SRP).

#### Core: Telegram for macOS 13.5.0 patch, layer 237 (r1215/core237)
- What: the core carries Telegram for macOS 13.5.0's core patch (telegram-macos 46a3378e) on top of release-13.5: layer 237 (`Serialization.currentLayer`), News's server-side settings (`FeedSettings.swift`, `FeedChannelCounts.swift`), the second Lean sync core ("one machine": `SyncCoreHost2`, `SyncCoreHosting`, `SyncCore/One`, `SyncCore/Sched`), Lean runtime and toolchain 4.36.0, `OggOpusDecoder`, `FFMpegAudioSamples`, the audio-session recording policy (Bluetooth only as A2DP output while "Recording: respect system microphone" is on), the MediaBox content and encryption-migration rewrite, a saved-messages index view, the device-contact import info table. Where it met our code the merge kept ours: our MediaBox rescan and shortest-store-time functions, `syncCoreVariant` in `AccountStateManager` next to `feedLiveReferences` and `readStatePushLedger`, the hardware-decode parameters of `FFMpegFileReader`, feed cache settings entry kind 7 (5 and 6 are our stored-post records).
- Where: `submodules/TelegramCore`, `Postbox`, `TelegramAudio`, `MediaPlayer`, `OpusBinding`, `build-system/lean`, `MODULE.bazel` (Lean 4.36.0), commits 48f71397c, 30dbfbcf5, 54b3c9083, 3e2f7ef7d.
- Upstream: the patch is Telegram's own (the macOS app's), not on Telegram-iOS 13.5. `ios_lean_sync_core` 2 keeps meaning the core path and the one machine is reachable only through the Debug override and the simulator environment (`leanSyncCoreServerKeyMayChooseOneMachine` false; see the CHANGELOG record).
- Sync: the next release merge of Telegram-iOS will bring its own version of these files; take upstream, then re-apply the entries above. tinyasr and tinylid: the macOS 13.5.0 patches are code commits in our forks (tinyasr 99160e98, tinylid 4dd2ba3f, branch r1215/core237, library version 7) and `third-party/tinyasr/BUILD` compiles the fork's sources as they are, with no build-time patch.

#### News is shown to every account, with a Nanogram Features switch (owner decision 2026-12-15)
- What: `isNewsFeedEnabled` ignores the server's `news_feed` value and Premium; it follows the build's feed API and `NanogramFeaturesSettings.news` (default on). Off: no News tab, no Add to News, no feed request or event (`newsFeedSwitchIsOn` in `TelegramEngineFeed`; the event reporter keeps its events queued), no stored-post cleanup, stored data kept; the Settings Contacts row follows the switch.
- Where: `submodules/TelegramCore/.../Feed/TelegramEngineFeed.swift`, `FeedEventReporter.swift`, `submodules/TelegramUI/Components/News/Sources/NewsFeedConfiguration.swift`, `ApplicationContext.swift`, `AppDelegate.swift`, `SharedAccountContext.swift`, `NanogramFeaturesController.swift`, `NanogramFeaturesSettings.swift`, `PeerInfoSettingsItems.swift`, `SettingsRowViews.swift`; commits 0511d7a38, 43493f175.
- Upstream: no (upstream shows News by server key and Premium). Sync: keep the switch reads in the gate and in the engine when merging feed changes.

#### News: the feeds' ads requests are serialized per account (shared core, also the Mac)
- What: `feed.getSponsoredMessages` for For you and for Added go out one after the other (`FeedSponsoredRequestGate`), not back to back; the second answered `420 FLOOD_WAIT_3` in the 13.5 report.
- Where: `submodules/TelegramCore/Sources/TelegramEngine/Feed/FeedSponsoredMessagesContext.swift`, test `FeedSponsoredRequestGateTests`.
- Upstream: the News feed is upstream 13.5 code; the gate is ours. Sync: keep the gate when merging feed changes.

#### Settings: Nanogram Features section, Transcription languages, Debug Settings rows (SET-01..12)
- What: Nanogram Features is a section of its own after Chat Folders in the classic list and in Settings v2, with Settings search entries; it keeps Search Operators, link options, On-Device Translation, widget, voice and News options. `SpeechToTextSettingsScreen` (upstream 13.5's Data and Storage > Transcription) gets one added section, Languages for Voice Messages (download state, retry row, cached order; `NanogramFeaturesSettings.transcriptionLanguages`), and its row stays visible where on-device message transcription can run even when `speech_to_text` is premium or disabled (upstream hides the whole row; only the dictation sections follow that gate now: `LocalMessageTranscriptionGate.isSettingsOffered`). The call switches (System Noise Suppression, Advanced Ducking, Group Noise Suppression, Thermal Video Limits) and the transcription Engine are Debug Settings > Streams & Calls rows.
- Where: `submodules/SettingsUI` (`NanogramFeaturesController`, `SettingsSearchableItems`), `Components/Settings/SettingsModel`, `ProfileScreen`, `DebugSettingsUI/DebugController.swift`, `Settings/DataAndStorageSettings`, `ChatInputDictationEngine`; commits 6f81e2348, ce960e5b3, fcb7de312, fc2e6648d, 8777903bd.
- Upstream: no (upstream has none of these rows). Sync: after a merge of `SpeechToTextSettingsScreen` or the Data and Storage controller re-apply the added section and the `isOfferedForMessages` gate.

#### Send Report replaces the Send Logs menu (iOS)
- What: `DebugController`'s Send Logs context menu (Logs, Share Logs, Group Call Logs, Call Logs, Notification Logs, Critical Logs, All Logs, Storage Stats), Send Profile Logs, Send MetricKit Reports, the per-crash Send and `DebugControllerEntry.sendLogs` are deleted, not hidden (owner request). The chat message menu has neither Send Logs nor a Send Report item (removed in c7a3d7643); Settings > Send Report is the entry. Send Report writes one streamed zip of every log (`DebugReport.swift`, `DebugReportSources.swift`: SSZipArchive instance API, 200 MB compressed cap, masking of phones, emails and push tokens, `storage.txt` through `DarwinDirStat`, README with sizes). Crash store 30; `MetricReportStore` has a 30-file / 4 MB quota per kind. Send Report and Debug Settings rows at the bottom of Settings v2.
- Where: `submodules/DebugSettingsUI`, `submodules/CrashReporting`, `Components/Settings`, `ChatInterfaceStateContextMenus.swift`; commits 83a6505f6, fa4e0d003, 9b81f263f, bd0a1cda2.
- Upstream: no. Sync: the next upstream change to `DebugController.swift` will conflict where the Send Logs menu was; re-delete, do not re-adopt. (The older line saying new exports "would need a `DebugLogExportKind`" is out of date: that type is gone.)

#### Store build: no wallet context, no dead Bot Widgets switch (App Review 5.6)
- What: `AccountContext` creates no `WalletContext` when `WalletConfiguration.buildOffersWallet` is false (upstream always creates one), `canPresentTonConnect` requires it, and the TON-address long-press sends no `wallet.getUserAddresses` there. The Bot Widgets row in Nanogram Features exists only where the WidgetRuntime extension can run; the old-system pill reads "Bot widgets need iOS 26 or later on iPhone or iPad." The Mac keeps `buildOffersWallet` true.
- Where: `submodules/TelegramUI/Sources/AccountContext.swift`, `Components/Wallet/WalletContext/Sources/WalletTonConnect.swift`, `ChatControllerOpenTonAddressContextMenu.swift`, `NanogramFeaturesController.swift`, `tools/dev/device_signing.py`, `tools/dev/tg`, `tools/dev/check_store_text.py`, `docs/release/store/reachable-features.md`; commits 62ca70497, 35aad95dc, cb5328721, e319eca41.
- Upstream: no. Sync: none expected beyond the `AccountContext` hunk.

#### Diagnostics additions in AsyncDisplayKit and the heap census (iOS; the Mac shares ASDK)
- What: `ASLiveObjectCounters` (lock-free live counters by kind; `ASDisplayNode` init and dealloc add one relaxed atomic each) and live count and bytes per size bucket in `ASCGImageBuffer`; both are read by `MemoryDetailReport`. The heap census runs only on the first memory warning of the process while the app is active, with footprint at least 800 MB and compressed memory at most 256 MB (`HeapCensusBudget`). Diagnostics only: no other behaviour differs from upstream.
- Where: `submodules/AsyncDisplayKit`, `submodules/BackgroundDiagnostics`, `AppDelegate.swift`; commits 4ba018da6, 66e0e950d, d3d718bee.
- Upstream: no. Sync: keep the one-line counter hooks when merging ASDK.

#### Postbox and SQLite: queue drain, skipped prepares, deferred checkpoint, shared emoji view (shared core, also the Mac)
- What: (1) `PostboxImpl.setCanBeginTransactions(true)` drains queued internal transactions one per queue turn (`justDispatch`) and stops when a pause arrives; upstream runs them in one block. (2) `SqliteValueBox.prepareStatement` and `checkTable` skip and log a prepare or CREATE that fails for a transient or read-only condition (`isSkippablePrepareFailureCode`) where upstream traps. (3) The WAL threshold checkpoint runs as its own queue task after COMMIT, main process only (`setDefersThresholdCheckpoint`, `scheduleDueCheckpoint`); upstream checkpoints inside the wal hook. (4) A failed COMMIT gets no explicit ROLLBACK. (5) `SqliteWalWriteAccounting` does not count frames found at a connection's first commit. (6) `MediaBoxEncryptionMigration` writes `.encryption-migrated` after a complete sweep, and since 30dbfbcf5 (the macOS 13.5.0 core patch) that marker holds an "unchanged since last scan" watermark: the next sweep visits only files whose change time is newer than it (`scanMigrationGroups(changedSince:)`, local volume and one device only; otherwise the marker is removed and every file is scanned), not a 3-day skip. (7) `Postbox.sharedItemCollectionsView` and `SharedItemCollectionsViewSource` (ours): emoji-pack readers use one shared live view kept 20 s after its last reader instead of `itemCollectionsView(count: 10000000)`. (8) Slow-transaction lines carry commit time and Low Power Mode.
- Where: `submodules/Postbox/Sources` (`Postbox.swift`, `SqliteValueBox.swift`, `SqliteWriteAccounting.swift`, `MediaBoxEncryptionMigration.swift`, `SharedItemCollectionsView.swift`), `TelegramUI/Sources/AppDelegate.swift` (cleanup task wait, synchronous log flush before suspension, reindex timestamp), `SharedWakeupManager.swift`; commits fa8f031a6, 421e1d43f, 9419f0abe, f682f5075, 72ac8c285, c732ef160, b7fbcf2f0, 2614c22c4, 6c5e22c2f, cf1c4512c.
- Upstream: no. Sync: re-apply on a merge of `Postbox.swift` and `SqliteValueBox.swift`. Telegram-Mac's own callers of `itemCollectionsView(count: 10000000)` for emoji packs were not touched and can adopt the shared view.

#### Network: engine request timeout, notAForum, gzip_packed media (iOS; the engine fork is shared with the Mac and Android)
- What: mtproto-engine fork pin 77bac29 (upstream f2807beb merged) then 9f73f13: the request timeout runs from the first timed request in the session, not from the last packet received alone (a fix that can go upstream), and routine per-call trace lines are Debug (a logging policy that stays ours; the host keeps Debug only with the `NanogramRustEngineDebugLog` default). `RustNetworkSession` logs one completion line per call. `LoadMessageHistoryThreadsError.notAForum`: a stored peer that is not a forum is a permanent topic-list failure (upstream retries with backoff). `_internal_parseMediaAttachment` goes through `parseMediaData`, which unwraps `gzip_packed` (upstream parses the raw bytes). The share extension releases its share screen when the UI ends.
- Where: `third-party/mtproto-engine`, `submodules/MTProtoRustEngine`, `TelegramCore/Sources/ForumChannels.swift`, `State/ForumTopicListRetry.swift`, `Utils/MessageUtils.swift`, `ShareExtensionContext`; commits 261e79e37, 19c238a28, 1c577c308, 4bdf3cee0, 5d86d9679. The fork's own records list the engine difference.
- Upstream: partly (the timeout fix). Sync: the Android and Mac pins must name the same engine commit.

#### Calls: forks and pins (shared tgcalls, webrtc)
- What: webrtc db1815c (2bd3e3a): a raised client start bitrate also seeds the loss-based BWE v2 estimate (`SeedBandwidthEstimate`), where upstream only resets the delay-based limit. tgcalls 81ada61 and 42040ea: the iOS audio device restarts the voice-processing unit on an interruption end only after a real interruption began, or when the unit reports its IO is not running (upstream restarts it on every end event, including every app activation). tgcalls 7dedec1: 1:1 calls log a "Call stats" line every 5 s and at the end. App: `SharedCallAudioContext` logs the caller frames of audio output requests.
- Where: `submodules/TgVoipWebrtc/tgcalls`, `third-party/webrtc/webrtc` (the forks' own CHANGELOG.md and NANOGRAM-CHANGES.md have the detail), `SharedCallAudioContext.swift`, `submodules/TgVoipWebrtc/BUILD`; commits c9dbee561, a825a4c2a.
- Upstream: no. Sync: the Mac and Android take the same fork commits with their pins (the audio-device change is iOS only).

### Core performance round r1215 (Mac profiling 2026-12-15, shared core)
- Media box (Telegram-Mac encryption code in our core): the header verdict is cached by file identity (`MediaBoxHeaderVerdictCache`), so a lookup is one `lstat`. A failed or short probe is not a verdict (nil, not cached); a file that changed during the probe is not cached.
- State sync host: counter-stats and withheld read-state feeds sort by a tuple `sortKey` instead of `"\(key)"` (numeric order, deterministic).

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
  own: five internalized copies of std, about +790 to 840 KB of `__text` against one archive (App Store link mode; third-party/nanogram-rust/BUILD), and ld's duplicate-symbol warning for
  `_rust_eh_personality`. On the Mac, without the cfg the `aes` crate fell back to software AES: 13x the CPU time for
  media downloads (CHANGELOG.md, Unreleased).
- Where: `third-party/nanogram-rust/{BUILD,ios.rs,.cargo/config.toml,Cargo.lock}`, `third-party/mtproto-engine/BUILD`
  (fork), `third-party/wallet-engine/BUILD`, `submodules/tlottie/BUILD`, `third-party/tinyasr/BUILD`,
  `third-party/tinylid/BUILD`, `MODULE.bazel` (repin comment), docs/subsystems/mtproto-rust-engine.md,
  `submodules/MTProtoRustEngine/CLAUDE.md`, `third-party/tinyasr/CLAUDE.md`.
- Pin: `third-party/mtproto-engine` is klaipher/mtproto-engine `nanogram` (was the official TelegramMessenger
  repository), listed in `shared/shared-libraries.json` as a fork with base 39ca2bc4 + Telegram-Android 13.4.4 0ba93d87
  (39ca2bc4: Telegram-iOS 13.5's pin; 0ba93d87, merged 2026-12-06: the engine Telegram-Android 13.4.4 released, with
  the 2 s connect-racer hand-over and the additive `mt_set_init_connection_flags`, ABI 5); the fork carries the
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
  hook (the affected tests in one `tg test`, in batches of 8 below the soft free-space floor; `Make.py test` runs several
  `--target`, or one pattern such as `//pkg:all`, four at a time, `TEST_SUITE_JOBS`, where upstream runs them at
  bazel's default; c3ba62b75, dab5ed24c, c122ded8d); crash guardrails (no runtime-trap removal flags); parity gate with
  the Mac app.
- Where: `build-system/bazel-utils/swift_strict.bzl`, `tools/dev/lint/`, `tools/dev/parity/`, `docs/guardrails.md`,
  `build-system/Make/Make.py` (`test_patterns_and_jobs`, `is_single_test_label`).
- Upstream: partly (strict modules could be offered; the tooling is ours).
- Sync: keep `test_patterns_and_jobs` and `is_single_test_label` when merging `Make.py`'s `test`; tests in
  `tools/dev/lint/tests`, `tools/dev/tests`, `build-system/Make/tests`.

### Security hardening
- What: minimal entitlements per extension, optional Enhanced Security entitlements (on for TestFlight builds since the three App IDs have the capability; verified before each upload), hardened C-family flags,
  Lockdown Mode policy (`submodules/HardenedMedia`), code-block highlighter recursion bound (`third-party/libprisma`),
  WebRTC fork with security and crash fixes ported from tg_owt (upstream 13.2's own webrtc pin 590a8b23 already carries the CVE-2026-9119 fix; the login-part check in `UrlWhitelist` is upstream code now). Since 13.5 the fork is on M159, which has 11 of those 12 fixes itself (only ours that M159 lacks are carried), and libsrtp is v2.8.3 (Telegram 13.5 ships v2.8.0; v2.8.2 fixes an out-of-bounds read on short GCM+MKI packets, v2.8.3 (#857, since 2026-12-06) one in AEAD unprotect when cryptex meets RFC 6904 header encryption).
- Why: owner's security review (2026-11-04); remote DoS and key-handling findings.
- Where: `Telegram/entitlements.bzl`, `submodules/HardenedMedia`, `third-party/libprisma`, `.bazelrc`, `third-party/webrtc` (fork).
- Upstream: partly (libprisma and WebRTC fixes yes).
- Sync: libprisma is klaipher/libprisma `nanogram` (pin in `shared/shared-libraries.json`), which carries `TokenizeStats`/`TokenizeLimits`.

### Message widgets gates (13.2, 13.5)
- What: upstream's message widgets (a bot's HTML/CSS/JS) are on by default there, run in the app's process until the server's `ios_widgets_isolation` moves them to the 13.5 WidgetRuntime extension, and are switched off only by the server. Here (owner, 2026-12-02, replacing the hard-off of 2026-12-01) they are a normal user switch, off by default: Settings ▸ Nanogram Features ▸ Bot Widgets (`NanogramFeaturesController`, footer: they run in a separate, sandboxed process), stored by `MessageWidgetLocalSettings.setWidgetsEnabled` under a new key, `nanogram.messageWidgets.enabled.3`, so an "on" stored by an earlier build (`.enabled`, or `.enabled.2` from the Debug Settings switch, retired with ids 88/89) does not apply; `widgetsRun()` reads it. When on, widgets run only in the runtime extension, never in the app's process: `MessageWidgetIsolation.requiresExtension` treats the server's mode as `isolate-or-disable` in the app, so the placement is `.extension` where the extension exists and `.disabled` (the pill) elsewhere (a build without `WidgetRuntime.mobileprovision`, iOS < 26, the iPhone app on a Mac or visionOS); the server's kill switch still turns them off. The floor is lifted only in the WidgetHarness (`runWidgetsInThisProcess()`, in-memory, never stored) and per test (`inProcessAllowedForTesting`), where upstream's placement applies. The wallet for widgets stays off in the app whatever is stored (`walletRuns()` needs the harness's process flag; no screen offers it). `Telegram/BUILD` embeds the extension (`<app>.WidgetRuntime`, Enhanced Security entitlements) and its extension point (`Extensions/Nanogram.appexpt`, `host_executable = "Nanogram"`) exactly as upstream, when `telegram_has_widget_runtime_extension` (Make.py: the profile exists among this build's resolved profiles; upstream's `resolve_configuration` checks the configuration repository's `provisioning` folder before this build's profiles are synced into it, so a fresh checkout built without the extension the first time; ours checks the staging folder, test `build-system/Make/tests/test_widget_runtime_profile.py`, 2026-12-05; on a merge of `Make.py` keep `provisioning_staging_path` in that check). A widget message that cannot run shows the unsupported-content pill with the reason (`chatMessageWidgetPillReason`: no extension here; the switch is off, with "Turn them on in Settings > Nanogram Features."; Lockdown Mode; otherwise "can't show this bot widget", `Chat.BotWidget.Pill*`) and an inert OK button; upstream's pill says "Update" and opens the App Store page (Telegram's `appstore_id`). The other gates stay: Lockdown Mode (`HardenedMediaPolicy.allowsMessageWidgets`) and the crash sentinel (`MessageWidgetCrashSentinel`: a source running when the app last crashed starts stopped, the static "Widget stopped" badge, for 7 days). `chatMessageWidgetRenderingEnabled` reads upstream's `MessageWidgetAvailability.renderingEnabled` (server kill switch and the placement; its parameter is still named `serverKillSwitchEngaged`) and our two offs. History: off by default since 2026-11-11 (tg-widget-rce: Telegram 13.2's engine had a published zero-click remote code execution in the app's process; our engine forks carry the memory-safety fixes since then), off in every build 2026-12-01 (App Review 5.6: the only switch was in Debug Settings), the extension not embedded from f3403096c until 2026-12-02. The runtime itself is upstream's 13.5 code on our twidget/widget-sandbox/quickjs forks (see "Shared native libraries, stage 2").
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
- Third-party under WebRTC (W5.3; 13.5): abseil is the Bazel module `abseil-cpp` (MODULE.bazel + .bazelignore, `local_path_override` into the fork's `third_party/abseil-cpp`, now klaipher/abseil-cpp `nanogram` e1105dd0 = d9b93ccc, Chromium's M159 roll, plus `ABSL_OPTION_HARDENED 1` and `ABSL_OPTION_USE_STD_SOURCE_LOCATION 0`, options.h equal to Telegram 13.5's, since 2026-12-07; the dep has no version because that checkout's module says "head"); libsrtp (v2.8.3, 64e5ecf1, since 2026-12-06; was v2.8.2, 448c27f9), crc32c, pffft, rnnoise-vad, fft4g and, new in M159, sframe (cisco/sframe 6a37f061, `:sframe`) come from the fork's `third_party/` and `common_audio/third_party/`; only `third-party/webrtc/config/crc32c/crc32c_config.h` is iOS glue. `third-party/webrtc/BUILD` is upstream's 13.5 BUILD with these in-package targets instead of upstream's vendored copies, and `-Iexternal/abseil-cpp+`. Sync: bump the fork pin, nothing else to port; if Apple Clang rejects abseil's lifetimebound use the fork's `nanogram/apply_abseil_workaround.sh`. Known gap: host `-c dbg` builds compile WebRTC and tgcalls with NDEBUG and abseil without it (`docs/subsystems/tgcalls/build-macos-linux.md`).
- 13.5: webrtc is M159 (klaipher/webrtc 645ecea72 = Telegram's telegram-m159 f52456fd65 merged with our changes since 590a8b23) and tgcalls is Telegram's 9437d612 merged (6f200ed7): the legacy 2.7.7/5.0.0 engine and tgcalls' livestream player are gone upstream, so our livestream decode savings went with them and the `setLivestreamHardwareDecoding` switch does nothing. The bridge lives only in the fork's `ios/` (the app-side copies 13.5 added under `submodules/TgVoipWebrtc/{Sources,PublicHeaders,tests}` are deleted, 638be2918). Upstream's top-level tgcalls `Tests/` is our `tests/` (`tests/camera_frame_rotation/`), because the two names are one directory on case-insensitive APFS. The app's TgVoipWebrtc glob leaves out `platform/darwin/**/*Test.cpp` (upstream compiles `H265RoundTripTest.cpp`, which has a `main()`, into the app library). Opus DRED (group calls, 1:1 protocols 10/11) is on with upstream's gating (GroupCallDredSettings, CallDredSettings, unchanged), but the weights are compiled into libopus (shared/opus/opus-options.sh `OPUS_DRED=ON`, no `USE_WEIGHTS_FILE`; the same tables as Telegram's blob, `shared/opus/dnn-blob.py`), so there is no download and no join wait (`NanogramOpusDred.weightsBuiltIn`, TelegramCallsUI/Sources/NanogramOpusDred.swift) and the WebRTC fork's `WebRtcOpus_DnnWeightsBuiltIn` lets tgcalls run without a blob (2026-12-05). Sync: keep `NanogramOpusDred` and its two call sites (PresentationGroupCall.startSettlingDredWeights, which must not touch `OpusDredWeightsLoader.shared` before the early return, and PresentationCall's 1:1 setup) when upstream changes the loader's call sites. After an opus or model bump, run `python3 -I shared/opus/dnn-blob.py --expect-sha256 <Telegram's pin>` (host-verify.sh does): a mismatch means our DRED no longer decodes Telegram's.md (13.5 merge). The video-call speaker rule is upstream's `CallVideoAudioOutputDecision` with our 3-attempt limit; upstream's screencast audio converter replaced ours.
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
  window of 2000 ids (an older id counts as seen), container mappings pruned after 1 h, network availability from one shared
  `nw_path_monitor` on iOS and macOS (`MTNetworkPathHub`, `MTNetworkPathState`; upstream: SCNetworkReachability plus a 5 s poll
  per transport) that also reports a link or VPN change with the network up as "available" again (the reconnect signal), never
  reports a usable first path, counts satisfiable (VPN on demand) as available and settles link changes within 1 s,
  `MTTimer` leeway min(10%, 1 s), the transport-scheme `lastResponseTimestamp` written at most every
  10 min; Low Data Mode Wi-Fi counts as cellular for automatic downloads (`NetworkType.swift`).
- Rust engine fork (2026-12-02, owner-approved): `third-party/mtproto-engine` comes from klaipher/mtproto-engine, branch
  `nanogram` (base: 39ca2bc4 + Telegram-Android 13.4.4 0ba93d87 since 2026-12-06, pin 9f73f13f since 2026-12-15 (upstream f2807beb merged, request timeout from the first timed request, routine per-call lines at Debug; abaf05e3 before); before, Telegram's
  39ca2bc4; `.gitmodules` url and branch, `tools/dev/upstream-sync/upstream-sync.json`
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
- Upstream: no for the items above. Sync: tests `RustEngineMappingTests` and the MtProtoKit tests for the session window, network availability (`MTNetworkPathStateTests`, `MTNetworkAvailabilityTests`) and timer leeway; upstream's `MTNetworkAvailability.m` still polls SCNetworkReachability, so an upstream change there is re-applied onto the hub, never merged back in.
- Rust engine idle wake-ups (2026-12-03, klaipher/mtproto-engine `nanogram`):
  the engine's reactor threads wake only for work that is due. Usage reports ride on turns a thread is awake for
  anyway; a thread without an open connection sleeps until its nearest deadline, an hour at most, or a command
  (Telegram's engine looks every 60 s); while a ping waits, the probe samples the kernel send queue every 0.25 s from
  the start only for a backlog of 16 KB or more, and a smaller one once when its TCP ACK is due or the pong is late,
  whichever comes first, then only once the pong is late (Telegram's: every 0.25 s from every ping until its pong);
  idle sessions sharing a thread send a ping or acks that are due soon together.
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
  msg_key while decrypting, builds each message's AES-256 key schedule in vector registers with the ARMv8 AES
  instructions and runs the IGE rounds as `asm!` with the chaining block in the destination register (2026-12-03,
  `crypto::aes_armv8`, mtproto-core's only `unsafe`, owner-approved; the `aes` crate stays the fallback), hashes
  client-made ids without SipHash, copies received and sent bytes fewer times, asks the kernel for the send queue only
  when it can have changed, keeps its per-pump buffers, and formats its per-call
  query trace only when the host keeps Info lines. The Swift wrapper installs that filter: `rustEngineLogFilter` in
  `RustEngineRuntime.swift` via the new C function `mt_engine_set_log_filter` (same rule as `rustEngineLogCallback`).
- Why: CPU and battery (owner, 2026-12-02). Small calls -40% instructions, downloads -26 to -40% cycles (CHANGELOG
  Unreleased, "Rust MTProto engine: the same work for about a quarter less CPU").
- Where: `submodules/MTProtoRustEngine/Sources/MTProtoRustEngine/RustEngineRuntime.swift`,
  `submodules/MTProtoRustEngine/CLAUDE.md`; in the engine: its NANOGRAM-CHANGES.md (three entries) and CHANGELOG.md.
- Upstream: yes for the engine changes (no behaviour change); the Swift filter needs the engine's new C function.
- Sync: keep `rustEngineLogFilter` equal to `rustEngineLogCallback`'s rule (a stricter filter loses network-log lines);
  engine: `cargo test --workspace` (`query_trace_log`, `ffi.rs` `log_filter_decides_whether_the_query_trace_is_formatted`,
  `message::tests::piecewise_decrypt_and_hash_matches_one_pass_reference`, `crypto::aes_armv8::tests`,
  `crypto::aes_ige::tests`, and once with `RUSTFLAGS=-Ctarget-feature=-aes` for the runtime-detected path); re-measure
  with `bench/nanogram-perf.sh --candidate`.

### Rust MTProto engine: ping cadence (iOS, and the Mac through the shared core; 2026-12-02)
- What: the engine pings at the round trip (tdlib's online timing) only while an answer is awaited. With nothing awaited the online main session pings every 15 s, cuts after 33 s without a packet and gives the server 35 s with every ping (also while busy); every other session idles on the offline timing (60-65 s, 135-140 s) whether or not the app is online. The first query after idling takes a ping along on the online main session; on the other sessions only when the last ping went out more than about a quarter of the disconnect delay that ping gave the server before it (about 35 s for a worker), however long the idle, so otherwise a worker's first query goes without one and the L08 probe cuts a dead link at about 2.0 s instead of 1.0 s. Upstream (TelegramMessenger/mtproto-engine 39ca2bc4) pings every session told it is online about every 2 s.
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
- Media bubble content node (ChatMessageMediaBubbleContentNode) treats an empty visible rectangle as off-screen, so a video scrolled out of a partly visible message releases its reader (upstream: any .visible counts).
- MTNetworkUsageManager (upstream: each instance syncs its own bytes 1 s after traffic) keeps pending bytes in one process-wide store per file, writes under a process-wide lock plus flock, coalesces the writes to 30 s in the foreground (1 s in the background and in extensions; a timer armed in the foreground is re-armed with the short window at the next byte after the switch) and flushes synchronously on background and terminate. Shared core, MtProtoKit; the Mac takes it with the core pin.
- Profile and Settings: the birthday row emoji (PeerInfoScreenLabeledValueItem) stops decoding while its row is scrolled off screen (upstream: always visible). The header title emoji are as upstream.
- Emoji frame buffer pools (DCTMultiAnimationRendererImpl) are flushed on background and memory warning (upstream never flushes them).
- Emoji frames for emoji layers (DCTMultiAnimationRendererImpl, `DCTFrameSurfaces.swift`; `MultiAnimationRenderTarget.acceptsPixelBufferContents`, true for InlineStickerItemLayer and EmojiKeyboardItemLayer) are IOSurface-backed BGRA pixel buffers from per-size pools, tagged with the frame images' colour space, plus an alpha-in-every-channel buffer for tinted layers; upstream gives these layers a CGImage over a malloc'd bitmap per frame (below the YUVA size). On device Core Animation kept the data providers of the small (64x64, 80x80) frame images for good (r1215 builds 202612162003 / 202612170103). Other targets and `loadFirstFrameAsImage` get CGImages as upstream. Sync: keep `DCTFrameOutputs` in every `Frame` construction and `contents(for:)` in the show paths on a merge of the renderer.
- Chat emoji and sticker panel data (ChatControllerNode, upstream builds it per chat and keeps it for the chat's life) is released 20 s after the chat is covered, at once in the background and on a memory warning, and rebuilt through our InputDataStartGate (touch-down, focus, demand or panel mode; nothing is rebuilt by itself on foreground); nothing is built while the chat is covered (except a text-focus prewarm), and a chat that released its data while covered runs the idle build again when it is refocused (the in-app quick-reply chat counts as always in focus); the idle build skips chats where nobody can post; the panel stays untouched while shown.
- EmojiPagerContentComponent.Item holds `itemGift` behind a box (public API unchanged); installed-pack items of the emoji and sticker panels are shared by all chats of an account (EmojiSharedItemCache, keyed by pack entry plus icon and tint variant, pruned off the lock to what the subscribed panel signals' last passes asked for, the full prune once every signal has committed a pass; upstream builds them per chat).
- Memory detail log line (BackgroundDiagnostics) also prints size_allocated per malloc zone.
- InlineStickerItemLayer.updateTintColor() skips its KVC writes when the tint and placeholder state are unchanged (upstream writes every call). Bundled animation bytes up to 128 KB (16 entries, LRU, purged on a memory warning) are cached by LottieComponent, and the emoji search categories are served from memory (invalidated by the writing transaction; shared core); upstream reads the bundle and the Postbox on every chat open. A covered chat list is not deferred: it follows the 10 s rule of the owner decisions (the hidden-updates gate was reverted).
- LegacyUI: the legacy TGLocalization is built on first read (warmed on a utility queue 3 s after launch) instead of on every strings update (upstream: built at launch).
- `ios_lean_sync_core` = 2 means the core path in our build: `leanSyncCoreServerKeyMayChooseOneMachine = false` (core commit 30dbfbcf5) keeps the number 2 on the core path and the string "2" off, while upstream 13.5 treats 2 as the one machine (SyncCoreHost2), here reachable only through the Debug override and the simulator environment. Sync: when the owner flips the constant, update this line and the Debug text.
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
  the WAL at 6000 frames (upstream: SQLite's 1000; 3000 until 2026-12-17), `journal_size_limit` 52 MB.
- Where: docs/subsystems/media-io.md, docs/subsystems/media-decode-and-voice.md, docs/performance/.

- Chat photos decode complete JPEGs at the drawn size (`ImageDecodeSizing`, used by `PhotoResources`), the photo picker issues thumbnail requests off the main thread, and `ChatHistoryListNode.processDisplayedItemRangeChanged` caches its whole-history scan per history view (all three differ from upstream; round 3, iOS UI performance).

- The new photo picker grid (MediaGrid, Telegram 13.2) runs with the iCloud thumbnail lane off, a background thumbnail filler that runs only while a library picker is open (foreground, not in Low Power Mode or at serious thermal state, 4 requests at a time), a 60,000 thumbnail cap on the store, requests issued off the main thread, a single image delivery for cells under 512 px, and a store that Storage Usage's "Clear cache" empties; upstream's grid runs unpaced with the iCloud lane on (`MediaGridPhotoLibraryServices.applyAppPacing`, `ThumbnailFillPacing`).
- Request de-duplication (2026-11-08, shared core): `photos.getUserPhotos` / chat-photo `messages.search` for the avatar gallery are shared between concurrent callers, kept 60 s (dropped at once when the peer's photo changes or the account edits a profile photo) and paused after a FLOOD_WAIT; the profile photo signal no longer restarts on presence/typing peer-view updates. Upstream sends one request per peer-view emission. Generic helper: `RequestCoalescer` (TelegramCore/Sources/Utils).
- Poll results (2026-11-08, shared core): an unchanged open poll that re-enters a chat view within 60 s of its last `getPollResults` is not fetched again at once (upstream fetches on every entry). The 30 s refresh while a poll stays visible and user actions (vote, voters list) are unchanged.
- Wallet requests (2026-11-08, Nanogram wallet, shared core): the automatic TON Connect session refresh on foreground runs at most every 5 minutes unless a wallet screen is open; a `WALLET_UNAVAILABLE` answer is remembered across launches for 5 minutes (a visible wallet screen asks at once). Upstream 13.2 has the wallet (`submodules/WalletContext`, `TelegramEngine/Wallet`); the throttle, the remembered `WALLET_UNAVAILABLE` (`WalletRequestMemory.swift`), the `WalletGetStateError` cases and `WalletStateRetryPolicy` are ours.
- Wallet compiled off in the iOS store build (2026-12-01, App Review 5.6): upstream shows the wallet when the server sends `wallet_available`. Here (and since 62ca70497 `AccountContext` creates no `WalletContext`, so `walletContext` is nil, and polls no TON Connect sessions or `wallet.getState` in this build) `WalletConfiguration.isAvailable` is `buildOffersWallet && wallet_available`, and `buildOffersWallet` is true only under `NANOGRAM_WALLET_ENABLED` (defined nowhere, like `NANOGRAM_PURCHASES_ENABLED`) or on macOS (the Mac's SwiftPM package cannot see the app's conditions; its Mac App Store edition must gate the wallet in the Mac app). The Settings > Wallet row and every iOS gate that reads `isAvailable` stay hidden; `Telegram/BUILD` claims no `ton`, `tonsite` or `tc` URL schemes; `walletFakesTransfers` (the dev-account fake balance) is DEBUG-only. Upstream's wallet-balance chip on another user's profile reads it too (`PeerInfoHeaderNode`, and since 13.5 profile v2's `ProfileSnapshotAdapter`). Gifts (13.5, 68be28f5f): the new on-chain sale and offer flows read the wallet through `giftWalletContext(context)` (`GiftViewOnchainSale.swift`, nil unless `buildOffersWallet`), so the store build takes upstream's own no-wallet paths (no on-chain buy, which would ask the server to create a wallet; no listing, offers or wallet moves; Grams total is earnings only); "Open Wallet", "Top Up" and the moved-to-wallet "View" are build-gated, the wallet-required alert says "Fragment listings are unavailable right now.", `makeGiftGramsBalanceScreen` opens the account's TON history without the wallet, and `presentGiftTonBalanceNeeded` (`GiftViewBuyGift.swift`) shows upstream's insufficient-Grams alert only with the wallet, else the balance-needed screen. Not done: `AccountContextImpl` still creates a `WalletContext` for every account in the store build (making it optional needs every `makeWallet*Screen` caller gated first). Sync: route new `context.walletContext` reads in Gifts through `giftWalletContext`. Tests: `//submodules/WalletContext:WalletConfigurationTests`.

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
- libopus builds from the klaipher/opus `nanogram` submodule (`third-party/opus/opus`, 11d5f9a6 since 2026-12-06, was 80d0c3d1 since 2026-12-03: xiph/opus v1.6.1 22244de5 plus upstream f1afc422 "Fix celt_sin()" and 228a0f85 "bbwenet bugfix" (CELT-only frames after SILK-only wideband ones are decoded with the bandwidth extension on), both only for the OSCE bandwidth extension, and since 2026-12-06 36 DRED, DNN and packet hardening commits from xiph main (eb925ce6..dc8b89d8; the apps decode DRED from call packets); drop the fork for the first official tag that contains all of them) with CMake + Ninja, no tarball; libwebp uses Ninja (2026-11-14). The options live in nanogram-deps (`shared/opus/opus-options.sh`, shared by iOS, Mac and later Android; OSCE speech enhancement compiled in behind the opt-in "Enhance voice messages" switch, models pinned in `MODULE.bazel`), with `OPUS_PRESUME_NEON=ON` so the Mac keeps NEON; the Mac moved from fixed point to floating point (CHANGELOG.md). Where: `third-party/opus`, `third-party/webp`. Upstream: no (upstream vendors the tarball and runs configure; 13.5 builds it with `--enable-dred` and `USE_WEIGHTS_FILE` (downloaded weights); we build DRED with the weights compiled in (2026-12-05)). The 1.6.1 release tarball is only test input for `//third-party/opus:opus_dnn_weights`; upstream 13.5 commits it (10 MB), we pin it as `http_file @opus_release_tar_gz` in MODULE.bazel (xiph URL plus osuosl mirror, sha256 6ffcb593; 638be2918). Sync: keep ours; delete the tarball again if a merge re-adds it (`catalyst-build/native-scripts/opus.sh` still names it); `NANOGRAM_REPO_ROOT=. python3 -m unittest discover -s shared/tests` (`CeltSinTest`, `BbwenetModeTest`) fails if the opus pin loses either fix; `shared/opus/host-verify.sh <opus checkout> <work dir>` builds it on the host and decodes a SILK-only wideband / CELT-only stream with the extension on.
- `catalyst-build/` (upstream's Mac Catalyst port: `gen.py`, `native-scripts/`, `tools/`) is not used here and is stale (checked 2026-12-03: no Nanogram script, `tg` command or doc builds with it; the Mac app is `../nanogram-macos`). It is kept only so upstream merges stay clean. Stale parts: `gen.py` names the old per-library Rust `*_archive` labels and derives `third-party/nanogram-rust/libnanogram_rust.a`, which no native script builds; `native-scripts/tinyasr.sh` and `tinylid.sh` build without the `accelerate` feature and Accelerate; `native-scripts/opus.sh` reads the deleted opus tarball. Before anyone uses it: map `//third-party/nanogram-rust:nanogram_rust_archive`, add `,accelerate` and `-framework Accelerate`, and build opus from the submodule.

### Branding and identity
- What: Nanogram name, icons (Sphere default), bundle names, Siri phrases, language packs; a lint keeps Telegram's name and logo out. Own bundle identifiers and team.
- Where: `tools/dev/lint/branding.py`, `Telegram/Telegram-iOS/Nanogram.icon`.
- Also: the app bundle and executable are `Nanogram.app` / `Nanogram` (`Telegram/BUILD` `bundle_name`, 2026-11-08); the Bazel target and `Telegram.ipa` keep upstream's name.
- Upstream: no.
- Also: intro tour (2026-12-01, App Review 5.6 and Telegram API Terms 2.2): `Tour.Text1` says "An **unofficial** app for the Telegram network"; upstream's "world's fastest" and "faster than any other application" claims are gone (Text2: tuned for speed and low battery use); Text6 credits the free Telegram cloud. Only `en.lproj/Localizable.strings` (RMIntroViewController reads it from the bundle). `Calls.RatingTitle` joined `NanogramIdentityKeys`.
- Also: own URL scheme `nanogram://` (2026-11-15, owner request: launchers such as one sec open Nanogram even when official Telegram, which also claims `tg://`, is installed). `Telegram/BUILD` registers it as a third URL type; `NanogramAppScheme` (NanogramFeatures) makes `AppDelegate.openUrl` treat a bare `nanogram://` as "bring the app up" and `nanogram://x` as `tg://x`, so the scheme is never handed back to iOS (which would reopen the app).

### Call switch defaults (iOS)
- Update 2026-12-16 (owner decisions on Debug Settings): livestream hardware decoding is cut (dead since 13.5), native camera
  frames and system noise suppression are always on (no switch; the automatic fallbacks stay), and "Circle Colour Decode" is cut
  (BT.709 stays). Their stored keys are ignored on decode. The text below describes the earlier state.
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

- What (back swipe preparation): the screen beneath the top one is prepared (always on; on by default since 2026-11-08, the Debug Settings switch "Back swipe: prepare the previous screen", id 148, its setting `backSwipePreparePreviousScreen` and the `backPrep=` hitch label were removed on 2026-12-01; a stored `backSwipePreparePreviousScreenDefaultOn` key is ignored). While a screen is idle (0.6 s after it settled), the screen beneath it in the stack is laid out and drawn off the hierarchy, so the edge swipe's start inserts a ready node instead of laying it out and waiting for its drawing. One level only, freed on a memory warning. A prepared screen whose rows change while covered (`NanogramCoveredContentDidChange`) is drawn again at most once per 10 s from its last preparation (`NavigationPopPreparation.contentRefreshInterval`, owner decision 2026-12-02); a new layout still prepares at idle, and a pop (swipe or back button) that starts in between draws the changed rows at its start (`interactivePopBegan`; `popNeedsSynchronousDisplay` and `topTransition` for the back button). Why: a 3 ms-sampled trace showed ~70 ms in `interactivePopBegan` per swipe start. Where: Display `NavigationContainer.swift` (`schedulePopPreparation`, `preparePopController`, `bottomControllerLayout`), `NavigationPopPreparation.swift`. iOS only (Display is not in `docs/mac-core-paths.txt`).

- What (async media previews): always on (the Debug Settings switch was removed 2026-11-08). While the user scrolls the chat list, a bulk insert (more than 3 rows, e.g. paging in more chats) no longer asks its rows to decode their media previews on the main thread (`ChatListSynchronousLoadingPolicy`, `userIsScrolling`); a preview may show a placeholder for a frame. First content, folder switch and jump to top stay synchronous. Differs from upstream. Why: a 3 ms-sampled stall showed ~40 ms of `mediaGridMessagePhoto` decoding for one row on the main thread. Not shared with the Mac. Incremental chat-list updates (not the first load, a folder switch, a jump or a bulk change) also load avatars and previews asynchronously (`ChatListSynchronousLoadingPolicy`, ad25f6c86); upstream sets `PreferSynchronousResourceLoading` for every non-animated insert.

- What (row reuse): always on (the Debug Settings switch, off by default, was removed 2026-11-08). Up to 8 ordinary chat rows that left a main chat list, folder or the archive list are reset and reused for the next rows of that list instead of building new nodes. Plain rows only; swiped, highlighted, typing, animating, forum, community, edit and context-menu rows are destroyed as before.
- Why (row reuse): building a `ChatListItemNode` costs more than the 120 Hz frame budget; reuse removes that cost from the scroll path. The owner measured it on a device.
- Where (row reuse): Display `ListRowPool.swift`, `ListView.swift` (`itemNodeRemovedObserver`, `containsItemNode`, `ListViewItemNodeRemovalPolicy`), `ListViewItemNode.swift` (`prepareForPoolReuse`, `poolResetLedger`), `ImageNode.swift` (`prepareForReuse`, `reuseLedger`); `AvatarNode.swift` (`prepareForReuse`, ledgers); `PeerPresenceStatusManager.cancel()`; ChatListUI `ChatListRowReuse.swift` (facts, refusals), `ChatListItem.swift` (`rowReuseRefusal`, `prepareForRowReuse`, ledgers, `nodeConfiguredForParams` split into `configureNewNode` / `configureReusedNode`), `ChatListNode.swift` (pool, observer, drain triggers); Not shared with the Mac.
- Upstream (row reuse): differs (upstream builds a new node for every row).
- Sync (row reuse): any stored property added to `ChatListItemNode`, `ItemListRevealOptionsItemNode`, `ListViewItemNode`, `AvatarNode` / `ContentNode` or `ImageNode` needs a reuse-ledger decision (the Mirror tests fail otherwise). A new optional child or view added by the apply must be removed in `prepareForRowReuse` or refused in `rowReuseRefusal`.

### Chat list cost (iOS, 2026-12-02)
- What: ChatListUI builds the folder tags' predicates once per mapping (`ChatListItemTagFolders`; upstream builds them per row and folder); the old screen's stories and archive tooltip notice reads take one answer (upstream leaves the live view open; the archive read could push the archive twice); a chat list row's typing dots animate only while the row is seen, in the lists that report their rows' visibility (`ChatListNodeInteraction.reportsRowVisibility`, set by `ChatListNode` and chat list v2; off by default, so the Settings previews' rows, laid out outside a list, keep their dots running). Additive APIs that change nothing unless set: CoreList's `reportsVisibleRows` (default on: rows report their visibility as upstream; turning it off suppresses it) and ChatTitleActivityNode's `isAnimationSuspended` (default off). Chat list v2 (ours) uses them: neighbour folder pages' rows are not visible, the header follows only editing and the selection, updates that change no row are dropped on the page's queue (`ChatListV2RepeatFilter`), skipped passes do not run the pinned tint's link (they set it once with their transition, so a folder switch still animates it); a folders update that changes only the tabs' unread counts applies in one pass without the 0.2 s animation (`chatListV2FoldersUpdateAnimation` on ChatListV2Model's `ChatListV2FoldersShape`, whose tabs have no place for a count; 50814d8fd, 2e835874f, owner decision CL-32).
- Why: main-thread turns, wake-ups and leaked account-manager views on the chat list (owner's device logs, build 202612021030: about 32 wake-ups a second in the foreground and heap growth; see CHANGELOG.md Unreleased).
- Where: `ChatListNode.swift`, `ChatListNodeLocation.swift`, `ChatListController.swift`, `ChatListTypingNode.swift`, `ChatListItem.swift` (ChatListUI); `CoreVirtualListView.swift`; `ChatTitleActivityContentNode.swift`, `ChatTitleActivityNode.swift`; ChatListV2Model/ListHost/Screen. Commits 351817056, ad6d69cbe, 35217b377, 5a60dde85, e16615bb9, d42796009, 162d9328a, 74e8e4bdf. Not shared with the Mac.
- Upstream: yes for the tag predicates, the notice reads and the typing dots (plain fixes); the CoreList property could go with them.
- Sync: `chatListItemTags` takes `tagFolders`; keep the shared `ChatListItemTagFolders` in `mappedInsertEntries`/`mappedUpdateEntries` when upstream changes them (`ChatListItemTagsTests`). A new live notice read in the chat list takes `take(1)`. `ChatTitleActivityIndicatorNode.didEnterHierarchy` must keep checking `isAnimationSuspended`. A new list of `ChatListItem`s sets `reportsRowVisibility` only if it reports `visibility` to its rows; `ChatListItemNode.setupItem` must keep setting the suspension before the apply.

### Chat list owner decisions (2026-12-02)
- What (emoji loops): reverted 2026-12-06 (owner: timers that stop visible animation hurt the UX). Custom emoji in chat list v2's previews, folder tags and folder tabs loop while visible again, as upstream; the two-loop cap and its parameters (b74959a4e) are gone.
- What (window size): chat list v2 reads its Postbox windows with 80 chats on each side of their point (`ChatListV2Window.navigationCount`, 160 rows), as upstream's `ChatListNode` does; it was 160 per side. A flight's window is moved ahead of it (`chatListV2WindowRequest`: the new window starts 24 rows above the loaded rows, `edgeThreshold + 1 + leadSlack`, instead of being centred on their end), so fast-scroll streaks still find the next window loaded at the smaller size, up to about 70000 pt/s with 50 ms loads (160 per side held about 105000).
- What (forum online count): chat list v2's forum header asks `messages.getOnlines` (forums of more than 50 members, every 30 s) only while the list is on screen and the app is in the foreground; upstream's forum list (`ChatListController`'s location context, our old screen) asks for as long as its screen exists. `PeerChannelMemberCategoriesContextsManager` stops a chat's online poll as soon as nothing subscribes (upstream asks on for the 60 s the context outlives its subscribers) and, on a return, asks at once only if the last answer is 30 s old (`RecentOnlinePolling`); new `recentOnline(..., isShown:)`. The poll is one per chat, and a topic's chat title asks for its forum's count only while the topic is shown with the app in the foreground too (`ChatControllerImpl.onlineCountVisibility`, the reply-thread branch of `ChatControllerContentData`; upstream asks for as long as the chat exists, covered or in the background); the topic's side list, made closed before its first open, counts as shown only once opened (`RecentOnlineScreenVisibility`; 39be4e639, owner decision CL-50/CL-61). A chat opened on the forum itself (view as messages) and the profile ask as upstream.
- What (topic-list retries): a forum topic list's page fill (`fillForumTopicListHole`, the old sync path) ends after a permanent server answer while the list stays open (`forumTopicListErrorIsPermanent`, the history fills' definite answers: CHANNEL_PRIVATE, CHANNEL_INVALID, CHANNEL_FORUM_MISSING, CHAT_FORBIDDEN, USER_BANNED_IN_CHANNEL, PEER_ID_INVALID, other 4xx but flood waits, TL_ errors) and backs off 5 s, doubling, to 5 min after transient ones (`forumTopicListRetryDelay`). `LoadMessageHistoryThreadsError` has `.server(MTRpcError)` beside `.generic`. Upstream (13.5) asks a failed page again on any error, 200 ms more per failure up to every 5 s, for as long as the list is open; its Lean sync core's topic-list machine (off unless `ios_lean_sync_core` or Debug Settings) is unchanged here.
- Why: owner decision 2026-12-02, from the chat list cost round's open questions (Q1, Q2, Q4a, Q4b): the emoji renderer's 30 Hz tick while the list sat idle, windows twice the design's, a poll running while the list was covered or the app in the background, a retry loop running unseen.
- Where: `EmojiTextAttachmentView.swift`, `TextNodeWithEntities.swift`, `MultilineTextWithEntitiesComponent.swift`, `HorizontalTabsComponent.swift`, ChatListUI `ChatListNode.swift`/`ChatListItem.swift`, `ChatListV2CustomEmoji.swift`, `ChatListV2PageInteractionHost.swift`, `ChatListV2ScreenFolders.swift` (b74959a4e, reverted 2026-12-06); `ChatListV2Window.swift`, `ChatListV2PageData.swift`, `ChatListV2PageView.swift` (03e6080c5, 2cfa42647); `RecentOnlinePolling.swift`, `PeerChannelMemberCategoriesContextsManager.swift`, `ChatListV2Screen.swift`, `ChatListV2HeaderModel.swift` (5316565fb); `RecentOnlinePolling.swift` (`RecentOnlineScreenVisibility`), `ChatListV2Screen.swift`, TelegramUI `ChatController.swift`, `ChatControllerContentData.swift`, `ChatControllerLoadDisplayNode.swift` (39be4e639); TelegramCore `ForumChannels.swift`, `ForumTopicListRetry.swift`, `ManagedChatListHoles.swift` (f43c5a3d0). TelegramCore is shared with the Mac (`docs/mac-core-paths.txt`); the rest is iOS only.
- Upstream: yes for the topic-list classification and the manager's stop without subscribers (plain fixes); the loop parameters could go as additive APIs; the window size and the visibility-gated header are chat list v2's (ours).
- Sync: Keep `recentOnline`'s old signature for upstream's callers (unknown is 0). When upstream changes `ChatControllerContentData`'s reply-thread online count or `ChatControllerImpl.updateIsOnScreen`, keep the title's count under `onlineCountVisibility` (`ContentData.init`'s `onlineCountIsShown`, the `appeared()`/`disappeared()` calls in `updateIsOnScreen`); no test catches that wiring reverted. `TemporaryCachedPeerDataManagerHostTests` cover only the visibility and polling rules (`RecentOnlineScreenVisibility`, `RecentOnlinePolling.whileShown`). The page reads its windows and leads its flights with one count (`ChatListV2PageData.navigationCount`). A new caller of `_internal_requestMessageHistoryThreads` that switches on its error must handle `.server`. Tests: `ChatListV2CustomEmojiTests`, `ChatListV2WindowTests`, `DCTMultiAnimationRendererTickTests`, `TemporaryCachedPeerDataManagerHostTests`, `ForumTopicListRetryTests`, `TopicListFixesTests`.

### Chat list in Postbox: rows, counts (iOS; Postbox and TelegramCore are the shared core, 2026-12-02)
- What: Postbox writes a chat's chat list row and chat list index row only when they change (upstream rewrites both, unchanged, on every history operation of the chat: each read mark, edit, mark-unread). New `PostboxViewKey.chatListTailCounts` / `ChatListTailCountsView` (Postbox) and `TelegramEngine.Messages.chatListTailCounts` (TelegramCore): what a tail chat list shows, counted from at most `count` table keys, named hole included; the contacts below a short chat list (ChatListNode, chat list v2) and the downloads row (ChatListController) read it, where upstream keeps a rendered tail view of 10 or 11 chats open. After another process's write, `ViewTracker.refreshViewsDueToExternalTransaction` refreshes the combined views that hold such counts (upstream refreshes chat list views there, no combined view). (The collapsed communities' summaries, P6, are the next entry: the first version was reverted, the second is equivalent.)
- Why: the chat-list round's P4 and P5 (owner decision 2026-12-02, a Postbox pass): statements and view work on every read mark, presence and message of a chat near the top of the list (the unchanged rows never reached the WAL: SQLite leaves a byte-identical cell unwritten); see CHANGELOG.md Unreleased.
- Where: `ChatListTable.swift`, `ChatListIndexTable.swift`, `ChatListTailCountsView.swift`, `Views.swift`, `ViewTracker.swift` (Postbox); `TelegramEngineMessages.swift` (TelegramCore); `ChatListController.swift`, `ChatListNode.swift` (ChatListUI); `ChatListV2PageData.swift`. Commits 7add3f8aa, 0bb754af8, 29e2c0287, 1ef1bd292 (holes kept, CL-78). The Mac gets the Postbox and TelegramCore parts with its core pin; its own chat list call sites are unchanged.
- Upstream: yes (plain fixes; the counts view is additive).
- Sync: keep `justUpdateIndexInPlace` in `ChatListTable.replay` and the unchanged-index `continue` in `ChatListIndexTable.commitWithTransaction` (`ChatListUnchangedRowWriteTests`, `ChatListFromScratchEquivalenceTests`). `ChatListTailCountsView` repeats the rules of `ChatListViewState.sample` and `ChatListView.init` (window, hidden chats but never a hole, as `groupPredicate`, `earlierIndex` trim, channel-with-a-user skip, highest hole, lowest named hole): when upstream changes them, change it too (`ChatListFromScratchEquivalenceTests`, TelegramCore `ChatListTailCountsTests`). When upstream changes `refreshViewsDueToExternalTransaction`, keep the counts' combined views refreshed there (`ChatListTailCountsViewTests`, the other-process steps of `ChatListFromScratchEquivalenceTests`). Keep `updateTrackedChatListHoles` after the combined views in `ViewTracker.updateViews`, so the holes the counts views name are current; no test catches it moved back (CL-65).

### Chat list: collapsed communities' summaries from one kept view (iOS; Postbox and TelegramCore are the shared core, 2026-12-03)
- What: upstream's chat list (`chatListViewForLocation`) maps every update of a list that shows a collapsed community ("Show as One Chat") through `mapToSignal` to `communityChatListItemSummaries(postbox:communityIds:)`, which makes a peer view per community, a top chat message view and an unread counts view over the linked chats again each time. Ours keeps one `PostboxViewKey.linkedChatsSummary` view while the list shows the same communities and sends each update with summaries read in a transaction that starts after the update's (`Postbox.linkedChatsSummaries(pairedWith:peerIds:value:)`, `Transaction.linkedChatsSummary`, TelegramCore `communityChatListItemSummaries(postbox:pairedWith:communityIds:)` and `(view:communityIds:)`). The view renders only each community's newest linked message, reads everything again on what the old views followed and after another process's write (`ViewTracker.refreshViewsDueToExternalTransaction`, which upstream does for no combined view), and names its linked chats in `openViewReferences`.
- Why: the chat-list round's P6 (owner decision 2026-12-03): three views and three transactions per list update.
- Where: `LinkedChatsSummaryView.swift`, `Views.swift`, `ViewTracker.swift`, `Postbox.swift`, `UnreadMessageCountsView.swift` (Postbox, 627780070); `CommunityChatListSummary.swift` (TelegramCore, 0a3a8be8a); `ChatListNodeLocation.swift` (ChatListUI, 4992ec326). The Mac gets the Postbox and TelegramCore parts with its core pin; its own chat list keeps the old signal until it moves to the paired one.
- Upstream: yes (additive: a view key, a transaction read, a pairing; the old signal stays).
- Sync: `LinkedChatsSummaryView` repeats what `MutablePeerView` (peer, cached data through the identity peer), `MutableTopChatMessageView` (the chat list index's message, by `getMessage(id)`) and `MutableUnreadMessageCountsView` (`peerCombinedReadState`, `peerCombinedReadStateMayHaveChanged`) read and follow: when upstream changes those, change it too (`LinkedChatsSummaryViewTests` compares with them). When upstream changes `communityChatListItemSummaries` or the community rows' merge in `ChatListNodeLocation`, change the shared pure parts, not a copy (`CommunityChatListSummaryViewTests`, `ChatListCommunitySummaryPipelineTests`). Keep the `.linkedChatsSummary` refresh in `refreshViewsDueToExternalTransaction` after the chat list views, and the pairing's read in a transaction of its own (`LinkedChatsSummaryPairingTests`); the pairing sends and disposes outside its lock and marks the read pending before starting the view (`LinkedChatsSummaryPairingStateTests`, a4478b37c).

### Performance, battery and log-volume fixes (iOS, 2026-11-11)
- What: back-swipe hitch windows close at the end of the swipe; the covered screen is redrawn when its rows changed (at idle, at most once per 10 s since 2026-12-02); unchanged chat rows keep their `stableVersion` on `allUpdated` updates (R20); only viewport rows decode photos synchronously at chat open; the delete dust snapshot is drawn at scale 1.0 and skipped above 900 pt; fling flights do not pin the sampling link to 120 Hz and do not pin the rate in Low Power Mode; chat-list media previews skip an unchanged layout; the send tap commits the keyboard autocorrection only when something is pending; "Network protocol dumps" is its own Debug Settings switch (off by default), MTContext dumps are skipped in app extensions, frame-hitch stacks are one per window; `account.getChatThemes` is not repeated for the same hash within 10 minutes.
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
- FFmpeg: `submodules/ffmpeg/Sources/FFMpeg/ffmpeg-9.0.2` = klaipher/FFmpeg `nanogram` d84c50bc (also Android's). Only source differences from the old copy: Android's `libavcodec/hevc/hevcdec.c` and `libavutil/encryption_info.c` fixes. (Since 2026-12-06 the submodule is `ffmpeg-9.1`, the n9.1 series, 2952fc32; "Forks ahead of Telegram-iOS 13.5" below.)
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
- SQLCipher (2026-12-16: now aaaf4006, SQLCipher 4.22.0 / SQLite 3.55.0, regenerated from the official `v4.22.0` tag, unmodified; boost_regex boost-1.93.0 a640597d; libprisma e5f012ea; Rust 1.100.1 with its own `sha256s`; wasi-sdk 35; rules_swift 4.5.0; Meson, SVT-AV1, Lean, flatbuffers stay behind on purpose; td is now 1.8.71 (b04fce43, official, no change to `tde2e`), see CHANGELOG Unreleased): `submodules/sqlcipher/amalgamation` = klaipher/sqlcipher-amalgamation `nanogram` 9948d5af (SQLCipher 4.20.0 / SQLite 3.54.1; no release tag was pushed). `sqlite3.c` and the three headers are byte-identical to the old vendored files; BUILD and Package.swift keep all defines and the `<sqlcipher/sqlite3.h>` include path. Android takes the same amalgamation but compiles it without `SQLITE_HAS_CODEC`, so its library is plain SQLite and never keyed (the fork's README; corrected 2026-12-06). Since 2026-12-06 the pin is fdc3aca9, SQLCipher 4.21.0 on the same SQLite, with `SQLITE_EXTRA_INIT_MUTEXED` ("Forks ahead of Telegram-iOS 13.5" below).
- Unneeded-code cleanup (2026-11-15): two branded RMIntro PNGs that were never bundled are back to upstream (shipped copies are in `Resources/intro`), and the twidget Cocoa shim is gone (the fork guards its imports). Both remove sync conflicts and diffs.
- QuickJS: `third-party/quickjs-ng/quickjs` = klaipher/quickjs `nanogram` f6fc68b9 (TelegramMessenger/quickjs b526a817 + the widget runtime's host API: auto-init properties, class prototypes on first use, string access, host-class global, host time and randomness, memory-limit hook, `JS_SetStopped`, dumps only on request). One engine for iOS, macOS and Android. The shim, `BUILD` and the C tests stay here; `JSInterruptHandler` now takes the `JSContext*`. VENDOR.md is a pointer to the fork's NANOGRAM-CHANGES.md. 13.5 (5c5b5d89): the fork carries 13.5's change 13 (91c6bb0: `js_parse_class` fails the parse on a recorded allocation failure instead of writing 4 bytes past the buffer) and does change 10 (`JS_SetStopped`) the way 13.5 does; `quickjs.c` equals 13.5's except our dumps guard, and `tests/quickjs_host_test.c` is 13.5's unedited file. 2026-12-04 (2e9ba705, telegram-macos 13.3.0's engine): the fork's base is TelegramMessenger/quickjs fbc91d85 (49 memory-safety, reference-count and parser fixes, interrupt polls inside Array/String/TypedArray built-ins), change 13 is Telegram's own (4d92d1a), and the eval check fbc91d85 adds reads `rt->uncatchable_pending` so a stopped runtime's eval is not "out of memory" (fork 16e009c). The engine is now newer than 13.5's.
- widget-sandbox: `third-party/widget-sandbox/widget-sandbox` = klaipher/widget-sandbox `nanogram` 1b21a48e (Telegram v0.6.3 line + Mac remote engine; nested QuickJS = klaipher/quickjs). Replaces the vendored v0.5.0 subset. Ours stay: BUILD, `WidgetSandboxIntl.swift`, the three policy test hosts. Since 13.5 (a779a510: the files of Telegram's bot-profile branch 733594c that 13.5 vendors, nested QuickJS 5c5b5d89) the runtime is upstream's and follows the v0.6.x limits (nesting 1024, 2,000 nodes, 4,000 canvas commands, 16 heavy boxes, layout budget 100000 + 50 boxes per element through `RenderTree::layOut`/`Runtime::stopForLayout`, 128 queries and 1,000 ms per task); our `renderWithinBudget` is retired. BUILD maps 13.5's `:VersionJSON` and `:PaintPolicyFixture` into the submodule. 2026-12-04 (204de742): merged with Telegram's widget-sandbox 914a5012 (telegram-macos 13.3.0: desktop core on Nova, engine in another process, Swift package split); what iOS compiles differs from 13.5's only by `WidgetRequestFailure::NotAllowed` and comments, and the new Rust, Nova and wasm trees are outside every glob. 2026-12-07 (c5e6c10a): merged with the Mac's safexpc3 d010eb0c and the Android line 8cc07581 (both engine designs, typed `SandboxConfigWire` XPC options); `WidgetSandboxIntl` also compiles `WidgetParseProbe.swift` (the IntlBridgeSource section calls `WidgetParseProbe.hit` under DEBUG). See `third-party/widget-sandbox/VENDOR.md`.
- tinyasr v7 on iOS (2026-12-07, 3554a0e8; the section "Speech libraries on the matrix unit" above has the pins): `tinyasr_session_new` has a `low_cpu` argument; `TinyASRStream` passes it with the paced clock, i.e. in Low Power Mode or at thermal state serious or worse (the Mac's policy); off otherwise. The model list is asked with `tinyasr_version()`, now 7. Upstream: no (tinyasr is ours). Sync: none.
- macOS TelegramVoip (shared core, 2026-12-07): `Sources/macOS/GroupCallContext.swift` follows tgcalls 765f5ffe's Mac bridge: 3-argument incoming-video completion (broadcast frames subscribed through `GroupCallBroadcastVideoOutput`), `useReferenceImpl` passed to the DRED initializer, `setIncomingAudioHandler`. Upstream: its release-13.5 macOS context has the same three. Sync: compare with upstream's file on each release.
- Widget painter: `LayerTreePainter` draws at most 16 nested filters (`kMaxNestedFilters`, `canNestFilter`); deeper filters draw their content unfiltered (a backdrop's source replay continues the outer count), as widget-sandbox v0.6.5 `paint-filter-depth` asks of clients. Ours; upstream's iOS client has it in the engine's paint limit.
- twidget and gumbo: `third-party/twidget/twidget` = klaipher/twidget `nanogram` a4f5391c (Android line 4769d72 + Mac cc044e7b + the iOS litehtml and Apple-layer edits; the fork's NANOGRAM-CHANGES.md says which of the 91 edits are carried, adapted or dropped). gumbo (13 limit changes) is the fork's `litehtml/src/gumbo`, byte-identical to the old `third-party/gumbo/{src,include}`. Behaviour differences from the old copy: bidi through the fork's own `reorder_bidi` (edit 47 not carried), calc through the fork's expression registry (48, 49, 56), the fork's `<use>`/var() handling (57, 58); the fork's Apple layer adds the Mac renderer's paint cache, patch and selection APIs, unused here. 13.5 (a23d9781): 13.5's litehtml and Apple-layer edits (VENDOR edits 92-129 and 200-208) are merged three-way; 13.5's layout budget and the fork's share one counter (`layout_over_budget()` and `layout_exhausted()`; a document stays exhausted, which our runtime handles the same since it stops the widget at the first overrun); the fork keeps its repeating-gradient guard and var() budget instead of 13.5's variants; `LHHostSupport.h` equals 13.5's. `third-party/twidget/tests/*.cpp` are 13.5's files. 2026-12-04 (8a76284): merged with Telegram's twidget 4e91abb (telegram-macos 13.3.0). iOS keeps gumbo (the Mac's html5ever parser, `litehtml/html5`, and `rust/` are outside the BUILD's globs); Telegram's two parser stops of 6f41081 are gumbo options, off for WidgetRuntime's parser and on for litehtml's own documents (400 open elements, clones up to input + 1 MiB; gumbo VENDOR changes 14, 15); the new container hooks keep iOS's 256 build levels and no matching-selector cap; Telegram's litehtml hardening comes in as is (2^25 px length clamp, generated content no sibling for structural selectors, counters counted once, C-locale numbers, grid/table/selector budgets). `external_test.cpp`'s `testACountedPrintWaitsForTheRun` now expects the stories after a hovered or classed middle story kept (13.5's copy expected them made again). 2026-12-06 (724c7f42): the fork takes Telegram-Android 13.4.4's twidget fixes (d6eabf2 bot profile page surface, safe area and viewport; 3b6c9b1 a scripted layer keeps its overflow clip; 21f54c1's 1024-URL / 4 MiB image limits), all in its top-level `core/`, which no glob of the iOS BUILD reaches: nothing iOS compiles changed (`third-party/twidget/VENDOR.md`).
- wallet-engine: pinned to klaipher/wallet-engine `nanogram` 44ae85c7 (was i582/wallet-engine e59e0d89): adds TON Connect envelope encrypt/decrypt, NFT transfer preparation and key rotation preview with both delivery forms (from Android's fork). iOS behaviour is unchanged: the encrypted-comment recipient key is still verified by default (`trust_recipient_public_key` is an opt-in that iOS never sets). No dependency change. 13.5 (44a8b4f4): base moved to i582 88df18f8 (13.5's pin: gasless and normal transfer variants, `ExactWithMode`, signData previews, TON Center DNS), which 13.5's app code needs; `upstream-sync.json` now tracks wallet-engine as a fork pin.
- libyuv: `third-party/libyuv/third_party/libyuv` (same path) = klaipher/libyuv `nanogram` 947f5326 = upstream 0b8dd231 (version 1977) minus `BUILD.bazel`, `WORKSPACE.bazel` and `libyuv.bzl`. Blob ids of the old copy equal upstream's (0 differing); the BUILD is unchanged. Android and Mac move to the same commit in their stages.
- Deleted vendored libraries (2026-11-14): `third-party/libjxl`, `third-party/XMLCoder` and `third-party/Swift2D` are gone (upstream still ships them; nothing links them). `upstream-sync.json` `removed_libraries` lists them and `sync.py` names any file a release changes there; delete such files again after the merge. Upstream: no. Sync: delete again if a merge re-adds them.
- BoringSSL: `third-party/boringssl/src` = klaipher/boringssl `nanogram` 29ccacfd = upstream tag 0.20261208.0 (c7106ddc, API version 45; r1215/ios-deps, 2026-12-15; 1c764cec = 0.20261105.0 before; the vendored 2ea3200c, API 43, before that). Upstream's Bazel build prefixes symbols with `BORINGSSL_PREFIX=bssl_bzl` since 0.20261208.0; we deliberately keep our BUILD unprefixed because the Mac CMake and Android builds are unprefixed and td, webrtc and tgcalls link the plain symbols. This row: minus every Bazel file that makes a package or repository boundary. `third-party/boringssl/BUILD` and `BUILD.generated.bzl` are unchanged in logic (upstream's util.bzl flags did not change; the new .cc files, the removed ones and the asm lists come through `src/gen/sources.bzl`). Android takes the same commit. The Mac now builds this same source with CMake (core-xprojects/boringssl in the Mac repository); the Mac OpenSSL 3.5.9 is gone. `submodules/OpenSSLEncryptionProvider/Package.swift` defines `TELEGRAM_USE_BORINGSSL` for the Mac. Not built.
- nanogram-rust lock (2026-11-14): `third-party/nanogram-rust/Cargo.lock` is seeded from the merged locks with no downgrades against any of the three source locks (mtproto-engine da4b2170, wallet-engine 44ae85c7, tlottie 92df98dc). Version deltas against mtproto-engine's own lock, which iOS keeps using: flate2 1.1.10 to 1.1.11 and crc32fast 1.5.2 to 1.5.5 (both newer, taken from the merged lock); bitflags 2.13.1 to 2.13.2, cc 1.4.2 to 1.4.7, cfg-if 1.0.4 to 1.0.5, find-msvc-tools 0.1.10 to 0.1.13, log 0.4.33 to 0.4.34, rustix 1.1.4 to 1.1.5 and unicode-ident 1.0.24 to 1.0.26 are raised to mtproto-engine's versions (the first draft had them lower, a downgrade for mtproto-core and mio). Checked with `cargo check --locked --release` in scratch.
- Upstream sync knows the moved libraries (2026-11-14): `tools/dev/upstream-sync/upstream-sync.json` `moved_libraries` maps the paths upstream still vendors (FFmpeg, openh264, rnnoise, libprisma, sqlcipher, libyuv, quickjs, widget-sandbox, twidget, webrtc third_party, ogg, opusfile, webp, boost_regex, wamr) to our fork branch or official pin; `sync.py` names the fork to patch for every file a release changes there. Upstream: no (our tooling). Sync: none.
- QuickJS and widget-sandbox are bumped together (2026-11-14): `third-party/quickjs-ng/quickjs` and the QuickJS nested in `third-party/widget-sandbox/widget-sandbox` (`packages/ios/Sources/CQuickJS/quickjs`) are both klaipher/quickjs (7613b6b7 then; 5c5b5d89 since 13.5; 2e9ba705 since 2026-12-04); keep them equal in every future bump (the manifest names both). Pins of openh264, rnnoise, libprisma, sqlcipher-amalgamation and twidget moved to the manifest's records commits. Where: `.gitmodules` gitlinks, `shared/shared-libraries.json`. Upstream: no. Sync: none.

### Differences added or changed by the 13.2 merge (2026-11-06)
- Lottie: upstream removed the C++ renderer it used before tlottie, and `LottieSettings`; iOS renders only with tlottie. Since 2026-11-11 the old renderer's submodule is gone here too: the Mac 13.2 merge dropped it as Telegram for macOS 13.2 did, so neither app builds it, as upstream. The Watch app kept a vendored copy until 2026-11-14, when it moved to tlottie too (next entry). Upstream: yes.
- Watch app stickers use tlottie, the phone's renderer (2026-11-14): the old vendored renderer package (Samsung v0.2 + 16 security cherry-picks) is gone; `Packages/TLottieKit` renders through tlottie's C API from `submodules/tlottie/tlottie` (same pin as the phone). tlottie is built as a no_std static library for arm64_32/arm64 watchOS and the simulator with a pinned nightly and `-Zbuild-std=core,alloc` (`Telegram/WatchApp/tools/build-tlottie-xcframework.sh`, run by the Bazel compile action and `tg watch`). `Telegram/WatchApp` is also now the source (the `tgwatch` repo is not available), no longer a synced snapshot. Where: `Telegram/WatchApp/`, `Telegram/prebuilt_watchos*`, `Telegram/CLAUDE.md`. Upstream: no (Telegram has no Apple Watch client in this form). Sync: none.
- Watch app libogg and libwebp are symlinks into the phone's submodules (2026-11-14): `OpusKit`'s `COgg` links framing.c, bitwise.c, crctable.h and ogg.h of `third-party/ogg/ogg`; `WebPKit`'s `WebPCore` links 133 files into `third-party/webp/libwebp` (same commits and bytes; the hand-written config.h files stay). libopus 1.6.1 in `OpusKit/Sources/COpus` is linked the same way into `third-party/opus/opus` (312 files; config.h stays hand-written). Where: `Telegram/WatchApp/Packages/{OpusKit,WebPKit}`. Upstream: no. Sync: none.
- Glass: matches upstream 13.2 by default (owner decision, revised). The luma clamp is installed on iOS 26 and 27 with upstream's ranges (`GlassBackgroundView.adaptiveLumaRange`: dark 0-0.874; light 0.22-1.0 on iOS 26, 0.125-1.0 on iOS 27). The Debug Settings switch for Apple's fully native glass was removed on 2026-11-07 (owner: it saves no battery; the clamp is one number per luma callback), so the clamp is always installed. Where: `GlassFixedLook`, `UIViewController+Navigation.m`. Upstream: same look, and since 13.5 upstream also looks up only the running OS's backdrop class name (our 13.2 single-lookup patch is gone; we keep only a `lumaClampInstalled` flag). Sync: none beyond the file's other entries.
- HLS: upstream's native player replaces the JS player we had optimised. Ours on top of it: the native part store plays a cached segment in place (`MediaBoxRanges` over the init and segment ranges, read by the FFmpeg reader with `startAt`; `HLSStreamingStorage.nativePartContent`), writing a temp file only for hardware AV1 (counted as `tempBoxHLS`); the playlist's byte ranges are overflow-checked and must all fit the file, the bandwidth estimate and dimensions are clamped (the Mac's 27ea951d); a muted inline video buffers 15 s ahead instead of 60 s (`hlsForwardBufferSeconds`, `HLSPlaybackController.setMaxBufferAhead`); hardware AV1 follows the device (`internal_isHardwareAv1Supported`) and the `ios_enable_hardware_av1` key is only a kill switch (present and false). Nothing changes what is sent to the server. Retry behaviour is upstream's (unbounded). Sync: keep `HLSNativePartStore`'s `MediaBox` parameter and the three `HLSVideoNativeContentNode` hooks when merging upstream's version. (The old open item, using our parts for cached segments, is closed.)

- State sync: the `State/Sync/` layout is upstream's. We differ in four small places inside it: `applyUpdateChannelState` writes nothing when the pts is unchanged and `applyUpdateMessageImpressionCount` writes nothing unless the view count grows (`UnchangedStateUpdates.swift`; the equal participants-count skip sits in `AccountMutableState.mergeChats`); and the `StaleChannelDiagnostics` log hooks (`UpdateInterpreter+Channels`, `ChannelPolling.pollChannelOnce`, `DifferencePolicy.applyDifferenceAnswer`; they return at once while logging is off). Nothing changes what is sent to the server. Sync: expect small conflicts in those three Sync files. Added later (perf/state-sync, 2026-11-11; none changes what is sent that upstream would send, except that byte-identical repeats are not): the read-state sync sends an accepted read mark once (`ManagedSynchronizePeerReadStates` compares operations by `PeerReadStateSynchronizationOperation.syncPayload`; new `PeerReadStatePushLedger.swift`; `SynchronizePeerReadState.pushPeerReadState` skips and records; the ledger is handed through `AccountStateManager` -> `FinalStateReplayer` -> `replayFinalState` -> `ReplayContext.readStatePushLedger` and noted in `StateReplay+ReadStates` `applyResetReadState` / `applyUpdatePeerChatUnreadMark`); read-state validation skips its `getHistory(limit: 1)` probe when a cloud message is stored (`dialogReadState`); `AccountStateEventHub.dispatch` opens no Postbox transaction when there is nothing to read; Postbox slow-view diagnostics (`combinedView(keys:file:line:)`, `ViewTracker.liveViewCountsDescription`). Since 13.5 there are two update paths: the old synchronizer and upstream's Lean sync core (`State/Core`, `TelegramCore/Sources/SyncCore`, Debug `useLeanSyncCore`). The push ledger and the probe skip apply on both (a08678596: `SyncCoreReadStateExecutors` answers an accepted mark `pushed` with no request, records a push only when every request succeeded with no server state noted meanwhile, notes the validation's dialog in the ledger, and skips the probe when a cloud message is stored), and so do `StaleChannelDiagnostics` (the core path's channel difference/too-long/reset commits in `SyncCoreChannelExecutors`), the server-hash sticker lists and the history-validation no-rewrite. The retry backoff is upstream's R-4 (`readStateRetryDelay`: 0.2 s per failure, at most 5 s, chat kept busy; our 1-30 s wait from 0f25ad665 is gone, the 30 s cap is an open owner decision), and upstream's R-2 keeps the local mark and pushes it instead of retrying. `docs/state-sync.md` describes both paths. Sync note for upstream merges: `Sync/StateReplay.swift`, `StateReplay+ReadStates.swift` and `FinalStateReplayer.swift` carry one extra optional parameter (`readStatePushLedger`), and `SyncCoreReadStateExecutors.swift` takes the ledger too; on a conflict keep upstream's body and re-add the parameter and the two `note(...)` calls, and if upstream changes `PeerReadStateSynchronizationOperation` or the push in `SynchronizePeerReadState.swift`, re-check `syncPayload` (it must cover everything the push sends) and that the ledger still records only a push whose requests all succeeded.
- History-fill confirmation: upstream's 200-id `messages.getMessages` is unchanged, but ids left out of a short answer (fewer entries than ids asked, no `messageEmpty`) stay stored and their hole is reopened (`StoredMessageConfirmation.unconfirmed`); upstream deletes them. On the Lean sync core path (13.5) upstream's `SyncCoreHistoryExecutors` closes nothing for such ids, a different but compatible rule we keep.
- Kept removed (ours): in-app updater, AppCenter, notification content extension, share-to-Telegram-team crash log.
- Debug Settings: upstream's seven new "legacy"/trace switches added to our curated list; widget debug tools, pts-limit override and remove-models not taken. 13.5: its rows for chat list legacy, settings v2, profile v2, speech models, the concurrent audio session, deleting local transcriptions, call video debug controls, screen share as camera, AV1 screen sharing, the two DRED overrides, the SIM plan check and `useLeanSyncCore` are taken (all ordinary visible rows); not taken: the widget rows (`widgetsInExtension`, `widgetEngine`; ids 88/89 stay retired), "[WIP] OS mic mute", chat companion, the pts-limit override, remove downloaded models, record/send dictation audio and export sync recording (both send files outside Send Report; the Send Logs kinds they would have needed are gone since r1215: owner decision). Tests: `DebugControllerEntriesTests` (ca52cfde8).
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
- Channel read metrics: `MessageReadMetricsTracker` arms one one-shot timer for the earliest 5-minute cap of a read in view (`capDeadline`; owner decision 2026-12-02) instead of upstream's 0.1 s heartbeat (ours was 1 s until then), and splits time exactly at the activity cutoff, on upstream 13.5's tracker. Same public API (the News feed uses it too). Upstream: no. Sync: re-check against upstream's `ReadMetricsContractTests` (real-time) and `MessageReadMetricsHeartbeatTests`.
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
- Sync: expect conflicts in `AnimatedStickerNode.swift` (status; `play()` registers with the shared frame clock instead of starting a timer, and the background gate lives in `AnimatedStickerFrameDriver`, see "Chat screen wake-ups"). `BatchVideoRenderingContext.swift` uses upstream's single queue but carries other fork changes (VideoToolbox reader budget c2c22996a, looping-reader rewind 019e83797, MPEG-4 Part 2 tiles 3847647fa): expect conflicts there too. Tests: `//submodules/AnimatedStickerNode:AnimatedStickerNodeTests`, `DebugControllerEntriesTests.testRetiredParallelDecodeKeysAreIgnored`.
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
- Sync: `MessageTranscriber.run` hands over to `runNanogram` after upstream's `decide`; keep the tinyasr pass as `writeWithTinyASR`. `LocalMessageTranscription.isEnabled` uses `NanogramOnDeviceGate`. Re-apply the file node's suffix lines (search "Nanogram: under a finished on-device transcription") and the two bubble taps. tinyasr and tinylid come from klaipher forks since 2026-12-03 (upstream's pins plus Accelerate; "Speech libraries on the matrix unit" below).

### On-device speech pipeline: lighter decode, fewer re-checks, release in the background (2026-12-02)
- What: (1) a voice message's Ogg Opus is decoded by libopus straight at 16 kHz for on-device transcription
  (`OggOpusPCMDecoder`, new in OpusBinding; `VoiceMessageAudio` in ChatMessageLocalTranscription) instead of
  upstream's Opus -> AAC .m4a (`convertOpusToAAC`) -> `MessageAudioDecoder`, which stays the fallback for anything that
  isn't one Ogg Opus stream and for video messages; the log's level is vDSP's, off the main queue. A granule position
  past the audio (a crafted file, up to `Int64.max`) trims nothing and can't overflow (`OggOpusPCMDecoderAtRate`). (2)
  `SpeechTrim` keeps its frame energies sorted (same answers, no full sort per query), and the dictation asks it once
  a buffer for its ranges, speech seconds and silence (`kept()`). (3) A dictation's language follows the language track
  (`LanguageTrack`, 2026-12-03, the owner on SO-91: "the best-practice way"; it replaced 2026-12-02/03's latest-30 s
  verdicts, late-switch walk and undo): tinylid hears each piece of speech once (closed at a 1 s pause or at 3 s; the
  open piece at 1 and 2 s), and a hidden Markov model over the pieces of the latest 30 s (tinylid's log-probabilities
  as evidence, 2.5 nats a change of language, the starting language 2 nats ahead, a close language's share mixed into
  short pieces, a 0.5-nat margin before a route the track chose changes) names the latest piece's language and where its
  run starts; the route follows it and the text from that run's start (from the last sentence end shown within a piece
  before it, `sentenceCut`, never back across text another language wrote) is written in it, the words shown before
  it kept, finalized or not, since the recognizer that wrote them is replaced there
  (`keptHead(of:before:includingVolatile:)`,
  `joined`; the new route, its stand-in, a hand-over's pack and the stop's pass hear from there; tinyasr commits a
  sentence only at a pause it hears as the end or 1.5 s after it, so the sentence before a turn is often unsure). One
  piece switches only when it alone outweighs the penalty; a switch later evidence doesn't hold up is undone when the
  language before it returns; a real second language whose pieces cover the two changes it costs stays; nothing older
  than 30 s of speech is rewritten (unless no timed word ends before the cut: Apple's untimed text); confirmed at a
  4-nat lead, reported (remembered) only when tinylid put the language on top of a piece of its run; `other` stands
  for the fallback only when sure at the bars and until a real language is confirmed. With
  a language confirmed the stop hears the open piece as the last one; with none, the stop's verdict on the latest 30 s
  is as before (the switch bar past the window, SO-86). Upstream hands tinylid the first 30 s at 1, 2, 5, 10 s and at
  every pause, judges by bars, replays the whole capture at every switch, and never hears a language turned to after
  30 s. (4) In Low Power Mode or at thermal state serious/critical a dictation's tinyasr stream gets
  `TinyASRClock.paced` (twice the wall clock's rate: half as many re-decodes of the open sentence;
  `DictationDeviceCapability.streamClock`, passed by `ChatInputDictationSession` to `TinyASRRecognizer.make(clock:)`).
  (5) `ChatInputDictationModels` releases the loaded models when the app goes to the background unless in use, and at
  once when a use ends there (upstream: a 60 s main-queue timer, which doesn't fire while suspended).
- Why: the owner (2026-12-02): speech recognition fast and light on battery, CPU and memory; (3) the owner,
  2026-12-03: detect a language switch after 30 s, then "do it the best-practice way, so it works as well as
  possible". Numbers (host M4): 58 s voice message 206 -> 30 ms CPU and +20.5 -> +3.9 MB peak; 300 s dictation's trim
  1412 -> 96 ms; tinylid ~2 ms a second of speech with Accelerate (450 ms a 30 s check on the NEON kernel), the speech
  heard about once (62 s of audio a minute against 158 with the latest-30 s verdicts); on held-out FLEURS dictations
  the track writes 1.6% of the speech in the wrong language (13.3% before; 8.0% if a switch kept only finalized words),
  misses 4 of 120 turns (75) and follows a later turn in 4.7 s of speech (23.3), as many false switches (engine
  CLAUDE.md, "The language track: the offline replay"); live stream 256 ms CPU per second of audio, paced 177-208;
  loaded models 34 + 55.5 MB.
- Where: `submodules/OpusBinding/Sources/OggOpusPCMDecoder.m` and its header, `ChatMessageLocalTranscription/Sources/VoiceMessageAudio.swift`,
  `LocalMessageTranscription.swift` (1); `ChatInputDictationEngine/Sources/SpeechTrim.swift` (2, 3); `DictationCoordinator.swift`,
  `LanguageTrack.swift` (3; its offline replay `tools/dev/dictation-lid-eval`); `TinyASR.swift` (`TinyASRClock`), `TinyASRRecognizer.swift`, `DictationDeviceCapability.swift`,
  `ChatInputDictation/Sources/ChatInputDictationSession.swift` (4); `ChatInputDictationModels.swift` (5). Commits: branch
  `perf/speech-pipeline` 7a7c4da27 (1), 7052d6df6 (2), 21ecf2d4e (the full-window rule, superseded by 33bd33e30),
  661a33ba4 (4), 3c4bc8612 (5), records 94e1c4a5a; branch `perf/speech` 33bd33e30 (the latest 30 s), 4f6a2431f (the
  granule), f33f47f3e (the text before the window kept), 506cde634 (the turn inside the window, the undo), c964a28dd
  (`TinyASRClockTests`); branch `polish/speech` 2d276d7a1 (SO-86: an unconfirmed late switch needs 0.80), c2b6bd034 and
  843e62f50 (SO-86 at the stop: its pass past the window with nothing confirmed needs 0.80 too); branch
  `fix/dictation-language-switching` 5b2a585cd (the language track, replacing the walk and the undo), 774abd831 (its
  offline replay), and the review's fixes (the words shown kept at a switch, the turn at a sentence end, a confirmation
  named by tinylid's top class, one trim scan a buffer, the replay's commit model; then the turn kept to the text part
  the cut falls in; the CHANGELOG names the commits);
  round/perf-2026-12
  4cde75a60 (tests), 77ba5c78d (SO-91: the switch back's walk hears back to the undo's cut; a first-piece stop of the
  confirmed language doesn't switch).
- Upstream: 13.5's engine has none of these. The libraries' own change (Accelerate) is "Speech libraries on the
  matrix unit" below.
- Sync: keep `VoiceMessageAudio.decodeOggOpus` first for `file.isVoice` in `LocalMessageTranscription.work` (search
  "Telegram's voice messages are Ogg Opus"); `SpeechTrim.sortedEnergies`, `latestKeptRanges` and `kept()`;
  `LanguageTrack.swift` whole; in `DictationCoordinator` the language track's pieces and decisions (`Configuration`'s
  `verdictPoints`, `pauseSeconds`, `minimumPiece`, `maximumPiece`, `languageWindow`, `track`; `track`, `pieceFrom`,
  `nextPoint`, `scheduleVerdict`, `openPieceRanges`, `runPiece`, `handlePiece`, `pieceSettled`, `follow`,
  `rewriteStart`, `sentenceCut`, `head(before:)`, `textParts`/`setTextParts`, `isRouteFromTrack`, `lastRealConfirmed`,
  `reportedUnwritable`, `confirm`), the stop's (`needsFinalVerdict` and the `.last` piece in `recognizerCompleted`;
  `runFinalVerdict`/`handleFinalVerdict` with `verdictRanges` and SO-86's switch bar past the window), and the words a
  switch keeps (`keptHead(of:before:includingVolatile:)`, `hearsFrom`, `joined`, `switchRoute`, `makeFailed` with
  `workingTextParts`, `replayCapture`, `publish`, `runFilePass`); `TinyASRClock.paced`/`function` and
  the `clock:` argument of `TinyASRRecognizer.make`; `appDidEnterBackground`/`appWillEnterForeground`/
  `releaseLoadedModels` in `ChatInputDictationModels`. Tests: `OggOpusPCMDecoderTests` (incl.
  `testAGranuleFarPastTheEndTrimsNothing`), `SpeechTrimTests.testEveryAnswerAfterEachAppendIsTheWholeRecordingsSoFar`
  and `testTheLatestKeptAudioIsTakenFromTheEnd`, `LanguageTrackTests` (all), the language track's section of
  `DictationCoordinatorTests` (from `testPiecesAtThePointsAtPausesAndEveryThreeSeconds` and
  `testEachPieceOfSpeechIsHeardOnce` to `testASwitchKeepsTheWordsShownBeforeTheTurnFinalizedOrNot` and
  `testASwitchTakesTheTurnAtTheLastSentenceEndBeforeItsRun`, with
  `testTheStopsVerdictHearsTheLatestSpeech`; the engine's `CLAUDE.md` lists them, Dictation step 3),
  `DictationReplayTests.testEnglishThenRussianSwitches` (its helper's `lockstep` feed), `testALateTurnToEnglishKeepsTheRussianBeforeIt`,
  `testAnEnglishSentenceInsideRussianIsKept` and `testAUkrainianTurnAfterRussianIsFound`, `TinyASRClockTests`,
  `ChatInputDictationModelsTests.testEnteringTheBackgroundReleasesWhatNothingUses`. Details and the hardware
  assessment: the engine's `CLAUDE.md`; the replay that tuned the track: `tools/dev/dictation-lid-eval`.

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

### Feed-only channels get the non-member read state before their posts are stored (2026-12-15, NET-7)
- What: `storeFeedMessages` installs `nonMemberChannelReadState` for a channel the page's new posts belong to when it is stored as not joined and has no read state, so adding the posts queues no `.Validate` for it (with its confirm transaction and log lines; 58 per `getForYou` refresh, and later pages no longer re-invalidate the same channel). `synchronizePeerReadState` already confirmed a Validate for a non-member channel without a network call, so this saves queued work, not `getPeerDialogs` requests; the few `getPeerDialogs` seen near a refresh come from other peers (joined channels without a read state), which this leaves alone on purpose. Tests: `FeedNonMemberReadStateTests`, `FeedNonMemberReadStateStoreTests`.
- Where: `submodules/TelegramCore/Sources/TelegramEngine/Feed/FeedPageStorage.swift` (`feedPeerIdsNeedingNonMemberReadState`). Ours; the feed is ours.
- Upstream: no. Sync: none expected.

### Watch login approval on the phone and the watch session at launch (2026-12-15, branch r1215/watch)
- What: the main app starts `WatchReportClient` (the WatchConnectivity session) at launch and installs `WatchLoginApproval`, so the paired Apple Watch can ask the phone to approve its QR login ("Sign in Apple Watch?", one tap, `approveAuthTransferToken`); with the app in the background it posts a local notification instead of an alert. New English strings `WatchLogin.*` (Localizable.strings).
- Where: `submodules/TelegramUI/Sources/SharedAccountContext.swift` (the `watchLoginApproval` property and the two lines that create it in the main app's init), `submodules/TelegramUI/Sources/WatchLoginApproval.swift` (new), `submodules/TelegramUI/BUILD` (dependency `//submodules/WatchReport`), `submodules/WatchReport` (router, client), `Telegram/Telegram-iOS/en.lproj/Localizable.strings`, `Telegram/WatchApp/Shared/WatchLoginLink.swift`. Commits 43d9ae46c, ba9189fb2.
- Upstream: no (Telegram has no Apple Watch client in this form).
- Sync: keep the init hunk in `SharedAccountContextImpl` and the BUILD dependency when merging upstream; the other files are ours.
- Presenter: the prompt decisions are the pure `WatchLoginPresenter` (`submodules/WatchReport/Sources/WatchLoginPresenter.swift`, commits 7f678b508, 9840b1651 and df86d3cf7); `WatchLoginApproval` only executes its actions. Ours, no upstream counterpart.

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

### News feed writes and main-thread work (iOS, 2026-12-02)
- What: Added's read commit writes only the read state, not the stored window (`addedFeedSnapshotReadMark` folds the mark in on read); feed stores skip a post the server sent back unchanged (`feedStoredMessageIsCurrent`) unless the page changed a peer it shows (`feedStoredPeerChanged`, `feedMessageShowsAnyPeer`: the rows' messages view re-reads only written messages); rows compare unchanged messages by identity (`newsPostMessagesAreEqual`), expanded rows keep their chat bubble while its inputs are unchanged (`NewsBubbleInputs`, the media settings included: automatic downloads, Power Saving's autoplay and the energy settings in effect, `NewsBubbleMediaInputs`, NEWS-12 c6952a1f8), the collapsed-text cut is cached by post for all rows (`NewsCollapsedCutCache`), gallery pictures load near the strip's visible part (`newsGalleryLoadsItem`), the hidden News page's bubbles count as off screen and its time labels sleep (`NewsFeedPageVisibility`), a row back in the window refreshes a stale time label (`refreshTimeIfStale`); Added state pushes that change no row only update the pill (`NewsAddedFeedBinding.stateUpdated`), For you's recommendation lookup is an index per state (`newsForYouRecommendationIndex`), `reportAdViews` returns with no ads.
- Why: about 34 MB of WAL a day from the For you store and per-read window rewrites; full Added rebuilds inside the scroll frame for every post read; chat bubble layouts on every minute tick; whole albums downloaded and drawn at once; media playing on the hidden page.
- Where: `submodules/TelegramCore/Sources/TelegramEngine/Feed/` (`AddedFeedContext.swift`, `FeedCache.swift`, `FeedPageStorage.swift`), `submodules/TelegramUI/Components/News/` (`NewsFeedComponents/Sources/NewsFeedPostComponent.swift`, `NewsExpandedPostContentView.swift`; `NewsScreen/Sources/NewsAddedFeedBinding.swift`, `NewsForYouFeedBinding.swift`, `NewsFeedListView.swift`, `NewsScreenNode.swift`; `NewsFeedSupport/Sources/NewsFeedRows.swift`, `NewsExpandedPostLayout.swift`). Records: CHANGELOG (1df626026, edf90f677, dbebe177a, 1d0b293e3, 8cbc09fde); write measurements in docs/subsystems/channel-post-and-news-feed.md.
- Upstream: no. Sync: upstream changes to `commitRead`/`persist`, `storeFeedMessages`, `NewsBubbleSlot`, the gallery item's `setSignal`, `NewsFeedPostComponent ==` and the Added binding's observer conflict with these; keep the rules. Tests: `FeedReadStateTests`, `AddedFeedReadWriteTests`, `FeedStoredMessageTests`, `FeedStoredPeerRefreshTests` (TelegramCoreTests); `NewsGalleryLoadingTests`, `NewsForYouRecommendationIndexTests` (NewsFeedSupportTests).

### News feed: Added's requests and the preloaded News (iOS, owner decision 2026-12-02)
- What (deliberate differences from upstream): (A1) Added revalidates (`AddedFeedContext.revalidate`, two `feed.getFeed`) only while it is the page shown and at most once every 30 s (`NewsAddedFeedBinding.revalidateOnAppear`, `newsAddedRevalidation`; News's first open counts as one); an ask within the 30 s runs when they end if Added is still shown (`.at`, a one-shot timer the node cancels when Added stops being shown), so the New posts pill is at most 30 s late; upstream revalidated at every appear, foreground and Added tab selection. (A2) Added's read commit (read state, then `feed.readFeed`) runs at most every 3 s with the highest mark read (`addedFeedReadCommitInterval`; upstream 0.5 s) and at once when Added stops being read, the app resigning active included (`AddedFeedContext.flushRead`, called from `NewsScreenNode.flushAddedReadIfNotRead` via `newsAddedIsBeingRead`; Mark All as Read flushes); a commit never sends a mark older than the feed's (`addedFeedReadCommitPosition`), a pending mark is committed at the context's deinit, and no commit is ever cancelled (upstream's `readRequestDisposables`, disposed at deinit, is gone). The first page sends the local mark again when the server's is behind it (`addedFeedReadMarkToResend`: a window stored with an unsent mark, then a kill; a failed `feed.readFeed`). (A3) News loaded beside the selected tab (`TabBarControllerImpl.preloadNeighbour`) builds only the page it opens on, the other at its first show (`NewsPreload.buildsPage`), and its rows load no posts' media until News first appears (`NewsFeedRowLoading.loadsMedia`, `NewsFeedListView.setLoadsMedia`, `NewsFeedPostComponent.View.mediaLoadingAllowed`; the expanded bubble through `ChatMessageFeedItemActions.loadsMedia`, which turns its automatic downloads off). The For you refresh batch stays 100 (owner's call).
- Why: the news feed perf round's open questions (owner's 13.5 log): two `feed.getFeed` per return from every post, `feed.readFeed` twice a second while reading, thumbnails fetched and the hidden Added page built at every launch for a News that may never be opened.
- Where: `submodules/TelegramCore/Sources/TelegramEngine/Feed/{AddedFeedContext,FeedCache}.swift`; `submodules/TelegramUI/Components/News/NewsFeedSupport/Sources/NewsFeedOpening.swift`; `NewsScreen/Sources/{NewsScreenNode,NewsAddedFeedBinding,NewsFeedListView}.swift`; `NewsFeedComponents/Sources/{NewsFeedRowLoading,NewsFeedPostComponent,NewsExpandedPostContentView}.swift`; `submodules/AccountContext/Sources/AccountContext.swift` (`ChatMessageFeedItemActions`), `submodules/TelegramUI/Sources/SharedAccountContext.swift` (`feedMediaDownloadSettings`). Records: CHANGELOG (a5ebe6c4e, 5b5365227, b568ff834; review fixes f260445fc, 1212530ad); News `CLAUDE.md`, "What opening News costs"; docs/subsystems/channel-post-and-news-feed.md.
- Upstream: no. Sync: keep `flushRead`, the commit interval and `sendAddedFeedRead` (no disposable kept: never reintroduce a set the deinit disposes) when upstream touches `markRead`/`commitRead`, and the resend in `loadInitial`; keep `revalidateOnAppear` at the node's three call sites, its owed timer and the `cancelOwedRevalidation` in `updateReadMetricsState`, and the `applicationIsActive` flush and the `buildsPage` guards at the top of `updateForYouList`/`updateAddedList`; a new media load in a News row must honour `loading.loadsMedia` (and set `hasDeferredMedia`). Shared core: the Mac does not use `AddedFeedContext`, so the TelegramCore change needs no Mac work. Tests: `AddedFeedReadCoalescingTests`, `FeedReadStateTests` (TelegramCoreTests); `NewsFeedOpeningTests` (NewsFeedSupportTests).

### News feed: For you's window and the stored-post cleanup (iOS, owner decision 2026-12-02)
- What: (B1) For you publishes a window of 300 items around the reading position (`ForYouFeedWindow`, `ForYouFeedContext.State.items`/`itemsAbove`/`hasItemsBelow`); the rest stays as references (at most 900, never the window or the stored top 300) and the list's edges bring it back without a request (`loadAbove()`, `loadMore()` before the server; `showTop()` for a scroll to the top, a pull, Reload Feed). Items dropped past the 900 are gone for good: a scroll back up skips from the window to the stored top 300, and those dropped below are not asked again (the bottom edge asks the server for its next batch). (B2) Posts the feed itself adds for broadcast channels the user is not a member of are recorded by day (feed cache kinds 5/6) and evicted by the BG processing task 7 days later when nothing needs them (`TelegramEngine.Feed.cleanupStoredPosts`, rules in `FeedStoredPostsCleanup.swift`; posts stored before B2, only by the 13.5 builds from 91a390571 (a day or two of use), have no record and are never evicted, a one-off backfill is decided after the device's FeedCleanup log, NEWS-60); a post that a message or draft of another chat names (a reply from anywhere, a reply or forward draft) loses its record when that is stored and is never evicted (`feedStoredPostsKeepReferenced`). Postbox gains `Transaction.evictMessages` (a removal not recorded in `RecentlyDeletedMessages`, no media file touched), `Transaction.openViewReferences` (chats and messages the open views hold) and `SeedConfiguration.messagesReferencedFromOtherChats` (once per transaction, the messages its `addMessages`/`updateMessage` inputs and interface states name in another chat); `OpaqueChatInterfaceState.forwardMessageIds` (set by `ChatInterfaceState.update`) carries a forward draft's ids to `setOpaqueChatInterfaceState`. The For you refresh batch stays 100 (`forYouRefreshBatchLimit`, owner decision).
- Why: upstream's For you list grew without a cap (+100 per refresh, +40 per load-more) and re-read every message at each change; the feed stored about a thousand posts a day for channels the user never joined, and nothing removed them (upstream has no cleanup of non-member channel history; it is cleared only when a chat is left or cleared).
- Where: `submodules/TelegramCore/Sources/TelegramEngine/Feed/` (`ForYouFeedWindow.swift`, `ForYouFeedContext.swift`, `FeedStoredPostsCleanup.swift`, `FeedPageStorage.swift`, `FeedCache.swift`, `TelegramEngineFeed.swift`), `submodules/TelegramCore/Sources/Account/Account.swift` (`feedLiveReferences`), `submodules/Postbox/Sources/` (`Postbox.swift`, `MessageHistoryTable.swift` `recordsDeletion`, `ViewTracker.swift`, `SeedConfiguration.swift`), `submodules/TelegramCore/Sources/SyncCore/SyncCore_StandaloneAccountTransaction.swift` (the seed's hook), `submodules/TelegramCore/Sources/TelegramEngine/Peers/TelegramEnginePeers.swift` (`OpaqueChatInterfaceState.forwardMessageIds`, `setOpaqueChatInterfaceState`), `submodules/ChatInterfaceState/Sources/ChatInterfaceState.swift` (`update`), `submodules/TelegramUI/Components/News/` (`NewsScreen/Sources/NewsForYouFeedBinding.swift`, `NewsScreenNode.swift`; `NewsFeedSupport/Sources/NewsForYouWindow.swift`, `NewsForYouInterests.swift`), `submodules/TelegramUI/Sources/AppDelegate.swift` (`runCacheReindexTasks`). Records: CHANGELOG (c1f8044ad, 7b3b11efd, 03b86f498, 169bdd27e, b1f182680, c76ce680e); docs/subsystems/channel-post-and-news-feed.md; submodules/Postbox/CLAUDE.md (the seed's hook).
- Upstream: no. Sync: upstream changes to `ForYouFeedContext`, `storeFeedMessages`, `MessageHistoryTable.removeMessages`, `ViewTracker`'s view bags, `PostboxImpl.addMessages`/`updateMessage`/the interface state setters/`internalTransaction`, `setOpaqueChatInterfaceState`, `ChatInterfaceState.update` or the BG cleanup task conflict with these; keep the window, the recording and the eviction rules (never evict a post outside a hole in any of its spaces, or one another chat's message or draft names). A new Postbox view kind that holds messages or a chat's history by id belongs in `ViewTracker.openViewReferences`; a new Postbox entry point that stores message attributes or interface states calls `noteMessagesReferencedFromOtherChats`. Tests: `ForYouFeedWindowTests`, `FeedStoredPostsCleanupTests` (TelegramCoreTests), `EvictMessagesTests`, `MessagesReferencedFromOtherChatsTests` (PostboxTests), `NewsForYouWindowTests` (NewsFeedSupportTests).

### Share sheet: subscriptions end when the sheet closes (iOS, 2026-12-03)
- What: `ShareScreenState` takes every subscription (recent peers, messaging requirements, page details, folders, the
  account peer, folder pages, community and topics) from a `ShareScreenSubscriptions` slot, and `stop()` ends them all
  and starts none after it. It runs when the sheet is dismissed (`ShareScreen.dismiss`, the host's
  `dismiss(completion:)` / `dismiss(animated:completion:)`), on the share extension's account switch and in both
  deinits. Upstream disposes them only in the state's `deinit`.
- Why: in the field a closed sheet's state outlived it, with about 440 Postbox views per use (one `multiplePeers`, ~174
  `peer`, ~173 `cachedPeerData`, ~92 `basicPeer`), each updated by every transaction, up to ten sets at once
  (APPCRIT-01, owner's log report of 2026-12-03). The holder is not proven; this defuses it.
- Where: `submodules/TelegramUI/Components/ShareScreen/Sources/{ShareScreenSubscriptions,ShareScreenState,ShareScreen}.swift`
  (6008b9525, 69cc4456a; tests 13d4302c0). Records: CHANGELOG.
- Upstream: partly. The helper and the dismissal hooks could be sent as they are; worth sending once the Memory Graph
  shows whether upstream code holds the state.
- Sync: when upstream touches `ShareScreenState`, every new `MetaDisposable` there must be `self.subscriptions.slot()`
  (a plain one is not ended by `stop()`), new entry points that subscribe check `subscriptions.isStopped`, and the
  `deinit` stays `self.subscriptions.stop()`; keep the `stop()` calls in `ShareScreen.dismiss`, the host's two
  `dismiss` overrides and the account switch. Test: `ShareScreenSubscriptionsTests` (ShareScreenTests).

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
- What: Settings > Send Report (and the top of Debug Settings, the visible row below it since 2026-12-01) sends one zip with a README, device, app and media-capability details, the app, extension and notification logs, critical logs, call logs, and crash and MetricKit reports, with phone numbers, emails and push tokens masked. Since r1215 (2026-12-15) the report is streamed with no raw-size cap (only the compressed archive is capped, at 200 MB) and the fine-grained Send Logs menu is gone (see "Send Report replaces the Send Logs menu" above).
- Why: testers had five or more log buttons and sent partial reports; upstream has no tester diagnostics flow.
- Energy and watch (2026-11-14): the report also holds `energy/energy.txt` (kernel counters of the app process, battery, Low Power Mode, thermal; the phone's numbers are not split by any switch, the watch's are split by its feature flags) and `watch/` (the paired Apple Watch's report: its own manifest, info, energy numbers and log lines, requested over WatchConnectivity, else the last background copy). The watch has no button. Where: `submodules/EnergyNumbers`, `submodules/WatchReport`, `Telegram/WatchApp/Shared/{EnergyNumbers,WatchReportPayload}.swift` (one source for phone and watch), `Telegram/WatchApp/tgwatch Watch App/Diagnostics`, `submodules/DebugSettingsUI/Sources/{DebugEnergy,DebugReportSources}.swift`. Upstream: no. Sync: additive; the only upstream-file hook is one call in `SharedAccountContext.init`.
- Energy report accuracy (2026-12-03, owner's report EN-01/EN-02/EN-04): `energy.txt`'s launch window is wall time (`CLOCK_MONOTONIC_RAW`) with awake time (`CLOCK_UPTIME_RAW`) beside it, and the phone splits it into foreground, background-awake and suspended/asleep time from `SharedWakeupManager`'s state (`inForeground`, `transactionsEnabled`); it also prints the process's footprint and lifetime peak, and this launch's disk writes by `DiskWriteAccounting` category against the kernel's `ri_logical_writes` (`unattributed` = the rest). The disk-write ledger keeps the launch/resume histograms per app build (`countersByBuild`), shown in `energy/first-frame.txt`. Where: `Telegram/WatchApp/Shared/EnergyNumbers.swift`, `submodules/DiskWriteAccounting`, `DebugEnergy.swift`, `DebugReportSources.swift`; docs `docs/subsystems/background-diagnostic.md`. Sync: two more upstream-file hooks, one call at the end of `SharedWakeupManager.updateAccounts` (`debugEnergyNoteAppActivity`) and the `build:` argument of `DiskWriteAccountingReporting.install` in `AppDelegate.startDiskWriteReports`; tests `EnergyNumbersTests`, `DiskWriteAccountingTests`.

- Heap census (2026-12-06; since r1215 on the first memory warning of the process only, while the app is active, with compressed memory at most 256 MB, no longer on entering the background): with a footprint of 800 MB or more, at most every 30 minutes, the short log gets one "Heap census:" line: block sizes holding the most bytes and the types of a random sample of blocks (class, Swift generic type descriptor, image+offset, or raw size) scaled to the heap. Why: the heap grows 0.3-0.7 MB per foreground second on every build since early November and no counter named the owner. Where: `submodules/HeapCensus`, `BackgroundDiagnostics/HeapCensusBudget.swift`, `AppDelegate.purgeMemory`. Upstream: none.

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
- Defining `NANOGRAM_PURCHASES_ENABLED` turns purchases back on for a build someone compiles with it; no iOS build defines it, so every iOS build is a store build.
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
  - TelegramCore Logger: early file lines are held until the stored Log to File setting is applied (upstream writes from launch with logToFile = true); push tokens are logged as a short prefix only. Short log: `ShortLogFilter` keeps routine MTProto/Postbox lines (also thread hole index initialisations and the Rust engine's non-main session pause/resume) out of the critlog and counts them; its summary line names only the kinds left out and is asked for before a line is admitted. In the Notification Service only (`Logger.setSharedLogger(_:shortLogLeavesOutDatabaseOpens: true)`, 2026-12-03) it also counts the routine lines of database opens that went as they should (48 of the 51 lines a push wrote); upstream writes them all.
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

## Forum and monoforum thread info retries stop on permanent refusals (iOS and Mac, shared core, 2026-12-07)
- What: `managedForumThreadInfoRetries` no longer asks again for a peer whose `getForumTopicsByID` / `getSavedDialogsByID` answered 400/403 CHAT_ADMIN_REQUIRED, CHANNEL_PRIVATE, CHANNEL_INVALID, PEER_ID_INVALID, CHAT_FORBIDDEN, USER_BANNED_IN_CHANNEL or CHAT_WRITE_FORBIDDEN; the refusal is kept for the session with the account's admin rights and participation, and a change of either asks again.
- Why: a monoforum the account cannot read was retried at the backoff for ever (about one request a second in a user's logs).
- Where: `submodules/TelegramCore/Sources/State/ForumThreadInfoRetry.swift`. Tests: `ForumThreadInfoRetryTests`.
- Upstream: no. The `upstream` branch (13.5) has the file unchanged and retries every failure for ever. Sync: keep ours when the file conflicts.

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
- What: Apple rules from the Bazel registry instead of upstream's submodules (rules_apple 5.5.0 with
  `build-system/patches/rules_apple-accept-any-certificate.patch`, rules_swift 4.4.0, apple_support 2.13.0, rules_xcodeproj); abseil as a
  module (since 13.5 at the M159 roll d9b93ccc, no module version); CMake, Ninja and Meson as external repos; libjpeg-turbo instead of mozjpeg (`third-party/libjpeg-turbo`); dav1d, libvpx and
  td at our own pins (libvpx follows a main commit after v1.17.0, since 2026-12-06 7455465e, 20 commits past 13.5's 83cecfe8 (below), with our arm64-simulator patch for iOS 26.0, not 13.5's ios7.0 variant; following a main commit instead of a tag is an open owner decision); one test simulator (`build-system/bazel-utils/test_simulator.bzl`, kept by `tools/dev/set-test-simulator.py`); xctestrunner carries only our `xctestrunner-xcresult-expected-failures.patch` (upstream 13.5's `xctestrunner-expected-failures.patch` covers less and is deleted, a165bf9a8).
- Ahead of Telegram-iOS 13.5 since 2026-12-06 (a014a48bb, 7aaed302e): Bazel 9.3.3 (13.5: 9.2.0), Xcode 27.3 (27C47, since 2026-12-15) in
  `versions.json` (13.5: 27.1, `xcode` and `deploy_xcode`), bazel_features 1.58.0, rules_cc 0.2.30, rules_shell 0.10.0, Go
  SDK 1.27.4, CMake 4.5.1 and Meson 1.11.2 (13.5: 4.1.2 and 1.6.0; Meson stays below 1.12 for Xcode's Python 3.9);
- Ahead of Telegram-iOS 13.5 since 2026-12-06 (a014a48bb, 7aaed302e): Bazel 9.3.3 (13.5: 9.2.0), Xcode 27.2 in
  `versions.json` (13.5: 27.1, `xcode` and `deploy_xcode`), bazel_features 1.57.0, rules_cc 0.2.29, rules_shell 0.10.0, Go
  SDK 1.27.4, CMake 4.5.1 and Meson 1.12.1 (13.5: 4.1.2 and 1.6.0; since 2026-12-16 Meson runs on a pinned standalone CPython 3.13, `build-system/python/meson_python.bzl`, because Xcode's Python 3.9 is too old for 1.12); SVT-AV1 4.3.1 (13.5: 4.2.0, unmodified);
  dav1d 1.5.5 from code.videolan.org (13.5: ali-fareed/dav1d 330e2067, 1.5.0+); libvpx main 7455465e, 20 commits past
  13.5's 83cecfe8 (VP9 fixes 61cd13437 and a533e17b3); WAMR 2.4.6 as a submodule (13.5 vendors 2.4.5); libwebp at
  991170bb on upstream's 1.6.0 branch (13.5 vendors 1.3.2); tlottie 59164037, v1.0.7 plus the Cargo.lock and AVX-kernel
  fixes (13.5: v1.0.6, 92df98dc).
- Forks ahead of Telegram-iOS 13.5 since 2026-12-06 (4448e5897, fc4d9d8df, bcd8f2d4a, de2ea6b8a, 59a3d9fc5, c22033521,
  fd9ee88d5, ade08359a; the forks' own NANOGRAM-CHANGES.md have the detail): FFmpeg 9.1, klaipher/FFmpeg 2952fc32 in
  `submodules/ffmpeg/Sources/FFMpeg/ffmpeg-9.1` (13.5 vendors 8.1.2 with 694934cc05): n9.1 plus our mov `stsd_count`
  guard, VideoToolbox attachment skip and libopusdec `osce_complexity`/`osce_bwe`, and the backports HEVC flush
  (2df6dab386), HEVC QP 75 (4a598d8451) and chained Ogg Vorbis over 64 KiB (d7643a0fe3); since n9.1 the tree's version
  file is `FF_VERSION`. libopus 11d5f9a6: v1.6.1 plus 38 commits from xiph main (celt_sin, bbwenet, and 36 DRED, DNN and
  packet hardening fixes; 13.5 builds the 1.6.1 tarball). SQLCipher 4.21.0 / SQLite 3.54.1, sqlcipher-amalgamation
  fdc3aca9 (13.5 vendors 4.19.0 / 3.53.4), with `SQLITE_EXTRA_INIT_MUTEXED=sqlcipher_extra_init` in `BUILD` and
  `Package.swift`. webrtc 2bd3e3a5 (f2477bfd before 2026-12-15; the loss-based BWE seed is in the Calls entry above): libsrtp v2.8.3 (13.5: v2.8.0), tg_owt's AudioDeviceMac empty-buffer guard (5f2a66e2)
  and `VideoDecoderFactory::ShouldParseReceiveQp()` (6b8027bb, default true), neither in 13.5's telegram-m159; the nested
  abseil is klaipher/abseil-cpp nanogram e1105dd0 (d9b93ccc plus an options.h equal to 13.5's). tgcalls 42040ea3 (765f5ffe on 2026-12-07, b1719415 on 2026-12-08; the CALL-02, CALL-03 and CALL-07 commits of r1215 are in the Calls entry above), at 765f5ffe:
  Telegram for macOS 13.4.0's 55fad0c0 merged, 33 commits past 13.5's 9437d612 (among them six crash fixes), plus the
  Mac picker commits. mtproto-engine abaf05e3: Telegram-Android 13.4.4's 0ba93d87 merged (13.5 pins 39ca2bc4): a racer
  for a slow connect gives way after 2 s, and the unused FFI `mt_set_init_connection_flags` (ABI 5). tinyasr 99160e98 (3554a0e8 before 2026-12-15; carries the macOS 13.5.0 patches as code commits):
  library version 7 (13.5 pins 58acbfd, version 6); tinylid 4dd2ba3f (e6752d24 before, same patch treatment); widget-sandbox c5e6c10a. twidget 724c7f42: Android 13.4.4's core renderer fixes, outside what iOS
  compiles. Sync: an upstream import that touches these paths keeps our pins unless upstream's are newer; for FFmpeg
  keep the directory name `ffmpeg-9.1` (upstream's is `ffmpeg-8.1.2`) and our BUILD's `FFMPEG_VERSION`.
- Where: `MODULE.bazel`, `.bazelversion`, `versions.json`, `.gitmodules` gitlinks, `build-system/patches/`, docs/local-development.md.
- Upstream: no. Sync: `tools/dev/native/check_shared.py --side ios`; re-check the rules patches on a bump; delete upstream's xctestrunner patch again if a merge brings it back (`build-system/bazel-patches/CLAUDE.md`). On an upstream import keep our `versions.json` `bazel`, `xcode` and `deploy_xcode` values unless upstream's are newer (the `app` line is upstream's), and keep the newer library gitlinks unless upstream moves past them.

### SVG parser fixes (nanosvg, iOS core copy, 2026-12-06)
- What: `submodules/Svg/LegacyImpl/Sources/nanosvg.h` (memononen/nanosvg 3e2a632c plus Telegram's commented-out
  closing lineTo and `nsvg__parseAttribs` in the shape handlers) carries upstream's later fixes: 419782d
  (CVE-2019-1000032, bounded rgb() parsing), 402437f (`url(` without `)`), ddd39e9 (gradient reference loops),
  dac455f and e7f5981 with 45eb9f8 (endless loops and malformed path data; numbers may start with a dot), 44e5e4c
  (arc division by zero), 239e102 (`nsvgParseFromFile` seek and tell checks). Not taken: the colour-hex half of 419782d
  (not a fix) and 5ed2222 (fixes a later rgb() parser this copy does not have).
- Why: crafted SVG data (wallpaper patterns and other SVGs from the network) could overflow a stack buffer, read out of
  bounds or hang the parser.
- Where: `submodules/Svg/LegacyImpl/Sources/nanosvg.h` (c8f14bd6a).
- Upstream: no (Telegram-iOS 13.5 still ships the 2019 copy); the fixes are upstream nanosvg's own, so they could be sent as is.
- Sync: if upstream changes this file, keep the fixes and Telegram's two patches; `diff` against memononen/nanosvg
  44e5e4c should show only Telegram's patches, the 419782d rgb() parser, 402437f and 239e102.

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
  completes foreground presentation (`ForegroundNotificationPresentation`). Its short log gets a start line and an outcome line per
  request (`NotificationServiceOutcome`), and the activity flushes the logs when it ends, is released or expires (2026-12-03).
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

### Chat screen cost: wake-ups, layout, Postbox and resume (iOS; core parts shared, 2026-12-02)
- What: (1) The emoji renderer stops playing an item of at most one frame once its frame is shown (`ItemAnimationContext.itemIsStill`); upstream keeps it playing, so a static custom emoji on screen held the 30 Hz tick and re-decoded its frame every second. (2) Typing/recording indicators in titles and chat-list rows draw synchronously (`ChatTitleActivityIndicatorNode.displaysAsynchronously = false`). (3) The next unread channel/topic at the bottom of a chat is recomputed on change (`changeDrivenRefresh`, AccountContext: unread totals of the main list and archive, or the forum's unread state; at most 1/s, 10 s heartbeat, nothing in the background) instead of upstream's 1 s poll. (4) A return to the foreground with unchanged inputs hands back the same `PresentationData` (`PresentationDataReuse`; distinct by identity) instead of a new theme and strings; the inputs include the local day and UTC offset (`PresentationDataLocalDay`), so a resume on another day or in another time zone builds again and lays out the dates relative to now, as upstream's every-resume rebuild does. (5) The 10 s forced visible-range refresh skips while the app is in the background and catches up after. (6) The reaction/poll-vote read acknowledgement skips a message that is already seen (`reactionsAndPollVotesSeenMessage`). (7) `ChatHistoryEntry.==` skips the message comparison for the same `Message` object. (8) Text bubbles compute per-character rects only for a streaming draft's reveal; the text layout cache does not reuse a layout without rects for a caller that needs them. (9) `stringWithAppliedEntities` runs its font pass once, after the entity loop. (10) `SemanticStatusNode` runs the display link for its endless states only while in the hierarchy. (11) Reply headers take the replied message's description lazily (`lazyDescriptionStringForMessage`). (12) Reaction counter characters are measured once per font (`ReactionCounterComponentBounds`). (13) Thread chats drop the history emission the thread-info view repeats (`isNewHistoryViewEmission`). (14) `MediaPlayerNode` removes its ready-for-display observer. (15) VISUAL (owner decision 2026-12-02): small video avatars stop after two loops (`AvatarVideoNode`), as upstream's other paths do; upstream loops them forever (bug).
- Why: the owner's 202612021030 log (main thread ~32 wake-ups/s in the foreground; heap +11 MB per resume, +13 MB/min while chatting); a code audit of the chat screen (branch perf/chat-history).
- Where: `DCTMultiAnimationRendererImpl`, `ChatTitleActivityNode`, `TelegramUI/Sources/ChatControllerContentData.swift`, `AccountContext/Sources/ChangeDrivenRefresh.swift`, `TelegramPresentationData/Sources/PresentationData.swift`, `TelegramUI/Sources/ChatHistoryListNode.swift`, `TelegramCore/Sources/State/{ManagedConsumePersonalMessagesActions,AccountViewTracker}.swift` (shared), `Chat/ChatHistoryEntry`, `InteractiveTextComponent`, `Chat/ChatMessageTextBubbleContentNode`, `TextFormat/Sources/StringWithAppliedEntities.swift`, `SemanticStatusNode`, `Chat/ChatMessageReplyInfoNode`, `TelegramStringFormatting/Sources/MessageContentKind.swift`, `Components/ReactionButtonListComponent`, `MediaPlayer/Sources/MediaPlayerNode.swift` (shared), `AvatarVideoNode`.
- Upstream: yes for (1), (6), (7), (9), (10), (13), (14), (15) (bugs or pure savings); partly for the rest (policies).
- Sync: conflicts likely in `ChatControllerContentData.swift` (the two next-unread blocks), `PresentationData.swift` (`updatedPresentationData`), `ChatHistoryEntry.swift` (`==`), `InteractiveTextComponent.swift` (the cache condition), `ManagedConsumePersonalMessagesActions.swift`, `AccountViewTracker.swift` (shared core: the `|> filter` with `isNewHistoryViewEmission` on the thread history signal). Tests: `DCTMultiAnimationRendererOneFrameItemTests`, `ChangeDrivenRefreshTests`, `PresentationDataReuseTests`, `ReactionsAndPollVotesSeenAckTests`, `ThreadHistoryEmissionTests`, `InteractiveTextCharacterRectsTests`, `StringWithAppliedEntitiesFontPassTests`, `SemanticStatusNodeOffscreenAnimationTests`, `LazyMessageDescriptionTests`, `ReactionCounterComponentBoundsTests`.

### Chat screen wake-ups: one sticker clock, timers that sleep (iOS; read metrics in the shared core; owner decisions 2026-12-02)
- What: (1) All playing `DefaultAnimatedStickerNodeImpl`s share one GCD timer on their decode queue (`AnimatedStickerFrameDriver`, `AnimatedStickerFrameSchedule`) instead of one repeating timer each; a tick takes the due frames, sends them to the main thread in one block and decodes the next ones, and the renderers' queue work for the tick goes out and back in one hop each (`AnimationRenderHopBatch`). Each sticker keeps its rate on its rate's grid since uptime zero (stickers of a rate, and 30/60 fps together, share wakes); nothing ticks while nothing plays or in the background. The driver holds each playback weakly: the node's holder owns it, and a playback released without `invalidate` (a node gone before its queued `play()` block ran) stops and is removed. (2) The bot-draft reveal pauses its display link while waiting for the next chunk (`TextRevealController.isWaitingForText`, `resume(at:)` replays the skipped ticks). (3) The quiz countdown pauses off screen (upstream never added its tracking node and inverted the pause flag) and runs its display link only in the last minute; above that one timer per change of its text (`PollBubbleTimerSchedule`). (4) The inline video badge rebuilds its status once per second of the position text, only while it shows one, on screen (`PlayerPositionTextSchedule`), instead of a 0.5 s timer per playing item. (5) The slow-mode ring is one linear Core Animation `strokeEnd` animation (`SlowmodeRingProgress`) instead of a 60 Hz timer. (6) Read metrics: one-shot cap timer (see "Channel read metrics" above). (7) The covered screen's content refresh at most once per 10 s; a pop by swipe or back button inside the wait draws the changed rows as it shows the screen (see "back swipe preparation" above).
- Why: the items the perf/chat-history audit reported for decisions (owner's 202612021030 log: main thread ~32 wake-ups/s in the foreground); the owner kept every visible result and removed the wake-ups.
- Where: `submodules/AnimatedStickerNode/Sources/{AnimatedStickerFrameDriver,AnimatedStickerFrameSchedule,AnimatedStickerNode,AnimationRenderer,SoftwareAnimationRenderer,CompressedAnimationRenderer}.swift`, `StreamingTextReveal`, `Chat/ChatMessageTextBubbleContentNode`, `Chat/ChatMessageRichDataBubbleContentNode`, `Chat/PollBubbleTimerNode`, `Chat/ChatMessageInteractiveMediaNode`, `Chat/ChatTextInputActionButtonsNode`, `TelegramCore/Sources/Utils/MessageReadMetricsTracker.swift` (shared), Display `Navigation/NavigationPopPreparation.swift`, `NavigationContainer.swift`. Branch perf/chat-history-wakeups.
- Upstream: yes for (3) (a bug) and (4), (5), (6) (pure savings); partly for (1) and (2) (the clock is a new structure; frames and timing are unchanged).
- Sync: conflicts likely in `AnimatedStickerNode.swift` (`play()`), `SoftwareAnimationRenderer.render`, `PollBubbleTimerNode.swift` (`updateValues`), `ChatMessageInteractiveMediaNode.swift` (`updateStatus`'s duration strings go through `positionDurationString`), `ChatTextInputActionButtonsNode.swift` (`updateSlowmodeProgress`), the two bubbles' reveal links. A new duration text built from `playerPosition` must use `positionDurationString`, or the badge stops updating. Tests: `AnimatedStickerFrameScheduleTests`, `AnimatedStickerFrameDriverTests`, `TextRevealControllerTests`, `PollBubbleTimerScheduleTests`, `PlayerPositionTextScheduleTests`, `SlowmodeRingProgressTests`, `MessageReadMetricsHeartbeatTests`, `NavigationPopPreparationTests`, `NavigationContainerPopDisplayTests`.

### Chat network refreshes follow the screen (iOS; core part shared, owner decision 2026-12-02)
- What: (1) Reactions are refreshed for the messages in the visible range, not every message of the loaded window. (2) Open polls are refreshed (`getPollResults`, 30 s) only while a chat shows them: `AccountViewTracker.setPollRefreshFollowsVisibility(true)` (iOS, `AccountContextImpl`) stops history views from registering polls and the chat history reports the polls on screen (`updateVisiblePolls`); upstream refreshes every open poll in every history view's window, covered or in the background too. (3) A chat's translation and fact-check requests: one in flight per message, then, after an attempt that did not help (read back from Postbox), 5 s doubling to 5 min (`PerKeyRequestBackoff`); keyed by the content asked about (`ChatTranslationRequestKey`, `ChatFactCheckRequestKey`), so an edited message is asked at once (review fix 100b82fdf); upstream re-sends at each visible-range change. (4) A predownload video's preload is one run for the in-chat prefetcher, the bubble and the chat-list prefetcher (`sharedPreloadVideoResource`); upstream runs one per caller and restarts it when the message scrolls into view.
- Why: network and battery: requests for messages nobody sees, retry loops, duplicate FFmpeg preloads (branch perf/chat-history-network).
- Where: `TelegramCore/Sources/State/{AccountViewTracker,PollRefreshRegistrations}.swift` (shared), `TelegramUI/Sources/{ChatHistoryListNode,AccountContext,InChatPrefetchManager,PrefetchManager}.swift`, `AccountContext/Sources/{ShownItemsReport,PerKeyRequestBackoff,ChatMessageRequestKeys,SharedPreloadRegistry}.swift`, `Chat/ChatMessageInteractiveMediaNode`; c2fceb57f, 90a52ea5f, 8357842d4 (review fix 100b82fdf), 71fda850d.
- Upstream: partly (policies; (4) and the backoff in (3) are plain savings).
- Sync: `AccountViewTracker.updatePolls` (its bookkeeping is `PollRefreshRegistrations`) and `wrappedMessageHistorySignal` (the flag check); `ChatHistoryListNode.processDisplayedItemRangeChanged` (whole scan without reactions, `accumulateVisibleRefreshes`) and the translation/fact-check `process` closures; any new upstream `preloadVideoResource` call for message videos or new screen showing live polls (must report). Tests: `PollRefreshRegistrationsTests`, `ShownItemsReportTests`, `PerKeyRequestBackoffTests`, `ChatMessageRequestKeysTests`, `SharedPreloadRegistryTests`.

### Speech libraries on the matrix unit (tinyasr, tinylid from klaipher forks; iOS)
- What: the submodules `third-party/tinyasr/tinyasr` and `third-party/tinylid/tinylid` come from our forks
  klaipher/tinyasr and klaipher/tinylid, branch `nanogram` (`.gitmodules`, `shared/shared-libraries.json` `kind: fork`):
  upstream's pins (tinyasr 5144cc9, library version 7, Telegram-Android 13.4.4's pin; Telegram-iOS 13.5 pins 58acbfd, version 6; tinylid 5fea3f0, Android 13.4.4's pin, 13.5 pins dc720ee) plus one code commit of ours
  each, the cargo feature `accelerate` (tinyasr 901eb45, tinylid 3e258cf), and records commits on top (the forks' own
  CHANGELOG.md and NANOGRAM-CHANGES.md), which the pins name (tinyasr 99160e98 since 2026-12-15, 3554a0e8 on 2026-12-07, was 95bf70ab; tinylid
  4dd2ba3f since 2026-12-15, e6752d24 before, was cd5b4ae, adds a 32-bit NEON kernel; the 2026-12-15 pins carry the macOS 13.5.0 patches as code commits). tinyasr carries upstream's 5144cc9 "fix bug of streaming words
  hanging after second pass" (live dictation no longer repeats, or leaves a piece of, the words a second pass has just
  frozen) as part of library version 7. `third-party/tinyasr/BUILD` and
  `third-party/tinylid/BUILD` build the crates (`:tinyasr_crate`, `:tinylid_crate`, linked through the one app-wide
  `//third-party/nanogram-rust:nanogram_rust_archive`) with that feature and link `Accelerate.framework` (`sdk_frameworks` on
  `TinyASR` / `TinyLID`): tinyasr's f32 products (attention, f32 weights, Silero VAD) and every tinylid multiply run on
  `cblas_sgemm` (AMX / SME) instead of the crates' NEON panel kernels; tinyasr's int4 / int8 weights stay on its own
  kernels. The BUILD comments also record why there is no LTO, no `apple-a13` and no other opt-level (measured).
- Why: battery and speed (owner decision 2026-12-02/03; library version 7 since 2026-12-07 by owner decision, which reversed the earlier keep-version-6 choice). M4 host, one
  thread: tinyasr file -17%, stream -8%, the same transcripts; tinylid a pass ~5x faster (54 -> 9.2 ms for 5 s).
  (Corrected 2026-12-06: upstream tinyasr force-pushed `main` once, on 2026-11-30, but 58acbfd is still an ancestor of
  upstream `main`; the note that upstream rewrote its history and no upstream ref reached 58acbfd was wrong.)
  Results agree with the NEON kernels to float rounding, but not bit for bit across thread counts any more: a
  threaded step splits the f32 products, and a stream's end-of-utterance probability differs in the third decimal
  (`TinyLibrariesTests.testAStreamOnThreadsWritesAsOnOne` compares it to 0.01; words and times are the same).
- Where: `.gitmodules`, `shared` (nanogram-deps e4c1b72, the round's cherry-pick of 04a67ea), `third-party/tinyasr/BUILD`, `third-party/tinylid/BUILD`,
  their `CLAUDE.md` ("Pinned", "Accelerate", "Build flags, measured", "Thread count is no longer bit-exact"),
  `tools/dev/upstream-sync/upstream-sync.json` (both pins name the fork); branches `perf/speech-build-flags`,
  `perf/speech` (7931981bc, 3c1824b2a, bb65d8ed0); 9a066cd83 on `perf/speech-build-flags` (flags measured, BUILD ready
  for Accelerate).
- Upstream: partly. The crates' feature could go to dkaraush/tinyasr and tinylid as is. Upstream's BUILD files have
  neither the feature nor the framework, and its `.gitmodules` points at dkaraush.
- Sync: `.gitmodules` keeps the klaipher URLs and `branch = nanogram` (upstream's say dkaraush); an upstream BUILD change
  conflicts in `crate_features` / the objc targets: keep `accelerate` and `sdk_frameworks`. When upstream moves a pin
  (`tg sync-upstream` reports whether it is in the fork's `nanogram`), merge that commit into `nanogram`
  (a plain merge: tinyasr's history shares 58acbfd with upstream's; never rebase: the branch only fast-forwards), then move
  the manifest and the pin; a change to the fork goes into its own CHANGELOG.md and NANOGRAM-CHANGES.md as well.
  Check: `cargo test --release --lib --features accelerate` in each submodule, an
  `aarch64-apple-ios` staticlib's `nm --no-llvm-bc -gU` (18 / 7 C functions) and `-u` (`_cblas_sgemm`), the engine's
  host tests (`ChatInputDictationEngineTests`), `python3 shared/check_shared.py --side ios`, and
  `python3 tools/dev/native/check_accelerate.py` (also run by the pre-push hook: the pin's `src/kernels.rs` still
  declares and calls the cfg'd `accelerate` module, its `src/kernels/accelerate.rs` calls `cblas_sgemm`, and both BUILD
  files keep the feature and the framework).

### Display-size photo decode and run-state marker (iOS; r1215 CR-3, CALL-04)

- `submodules/ImageDecodeSizing` (ours) gained `displayPixelSize` and `displayImage`; `PhotoResources.swift` uses them through
  `displayDecodedImage` in `chatMessagePhotoThumbnail`, `chatMessageVideoThumbnail`, `internalMediaGridMessageVideo` and
  `chatAvatarGalleryPhoto`, which upstream decodes at full size. The grid-video size closure reads the header instead of decoding. The pixels differ slightly from upstream's full-size draw (HEIC 6016 to 1170 px, `.medium`: mean channel difference 0.9, max 88-97/255, 1-2.7% of channels over 4): the thumbnail is less aliased; same mechanism as e7e423a05.
- Also display-size decode (r1215 CR-3): `chatWebpageSnippetFile`, `chatWebpageSnippetPhoto`, `chatSecretPhoto` (100 px blur source),
  `wallpaperImage` (screen pixels of the draw rect, no parallax headroom: the decode is drawn into a context of `drawingSize`, so headroom did nothing) and `PeerAvatar.swift` `peerAvatarRenderedImages` use `ImageDecodeSizing`
  (`filledSize`, `displayImage`); `displayDecodedImage` is now public for WallpaperResources. Upstream decodes
  all of these at full size. `AvatarNode` and `WallpaperResources` BUILD files depend on `//submodules/ImageDecodeSizing`.
- `submodules/BackgroundDiagnostics/Sources/RunStateMarker.swift` (ours) and the `startRunStateMarker` / `writeRunState` hooks in
  `AppDelegate.swift` (phase changes, call changes from CallKit and `sharedContext.hasOngoingCall`, a 30 s heartbeat on the existing 5 s timer while in a call; the file is written on a serial utility queue, synchronously only in `applicationWillTerminate`) have no
  upstream counterpart.
### A message stored again exactly as stored is a no-op (iOS and Mac, shared core, 2026-12-15)
- What: `MessageHistoryTable.processIndexOperations`, case `.InsertExistingMessage` (a message stored again under the same id and timestamp: history fills, overlapping fetches): when `isStoredMessageIdentical` finds the stored message equal to the new one it runs no `justUpdate`, so no row or index rewrite, no `Remove`+`InsertMessage` operations and no `stableVersion` bump (the views that showed it are not re-rendered). Equal means: id, timestamp, text, author, forward info, flags, tags, global tags, custom tags, thread (none), global id, grouping key, merged attributes byte for byte, embedded media byte for byte, shared media `isEqual(to:)` and the same reference multiset. Not skipped, as upstream: any difference; a message in a thread (its thread info is rendered from the thread index only when stored again); a reply to another chat; an attribute with associated media, stories or a peer that changed in the transaction; media with stories, associated media (`Media.mediaIds`: custom emoji, custom reactions, styled buttons) or a changed peer; a changed author or forward author or source (upstream rendered every store again from the peer table, a view's own peer update does not cover these; `MessageHistoryViewLateAssociatedMessageTests`). This holds for peers updated anywhere in the transaction (1bdc6f936): a peer updated before the store makes it not identical; a peer updated after it (hole fills update peers after `addMessages`) makes `PostboxImpl.beforeCommit` emit `Remove` + `InsertMessage` for the skipped message at commit (`replaySkippedIdenticalStores`), without rewriting the row. Text, signature and PSA type are compared by UTF-8 bytes. When every message of a peer was skipped the peer gets no operations entry (an empty one would still re-read it in the chat list replay and other views); accepted trade-off: a chat-list index out of step with the table is no longer healed by an identical re-store, and anchor writes in an all-identical transaction do not bump `transactionStateVersion`, so another process may do one extra fetch. `stableVersion` now moves only when the content changes. The unread counters still run `counterUpdate`; hole bookkeeping, `installedMessageActions` hooks and `noteMessagesReferencedFromOtherChats` are in `Postbox.addMessages` and untouched. Where: `submodules/Postbox/Sources/MessageHistoryTable.swift`; tests `MessageHistoryTableIdenticalReStoreTests`.

### History validation: `notModified` stamps and the core stamp skip posts that already carry the version (iOS and Mac, shared core, 2026-12-15)
- What: `HistoryViewStateValidation.swift`: the old path's `notModified` branch and the core path's `syncCoreHistoryValidationStamp` store a post again through `historyValidationRestoredMessage` (nil, so `.skip`, when it carries the channel's version and has no tag to lose; unseen reactions and poll votes are still stored again; `removingTag` is a change of its own, `attributesChanged = attributesChanged || !versionIsCurrent`). Upstream stamped every post of the batch each time. In effect the second of two concurrent batches of different views writes nothing. Where: `HistoryViewStateValidation.swift`; tests `HistoryValidationRestoreTests`, `HistoryRulingsM5bTests`.

### Disk writes: MediaBox plain partials, the WAL ledger (iOS and Mac, shared core, 2026-12-15)
- What: `MediaBoxFileContextV2Impl.processWrite` (plain partial files) no longer rewrites ranges the file map lists when it stores a fetch's part (`skipsFilledRanges`; local stores and `replaceHeader` still overwrite; the encrypted partial compares the overlap, the plain one trusts the map). The disk-write ledger: the "Postbox WAL writes by transaction" line adds `; by file:` totals (`TransactionWriteAttribution.fileTotals`); frames a commit outside a transaction appended count as the site `outside-transaction:0` (`SqliteWalWriteAccounting` accumulates them until the next transaction's take); the launch breakdown gets a "Postbox WAL attributed to call sites" line (`DiskWriteSnapshot.walAttributionLine`). Where: `MediaBoxFileContextV2Impl.swift`, `SqliteWriteAccounting.swift`, `TransactionWriteAttribution.swift`, `Postbox.swift`, `DiskWriteAccounting`; tests `MediaBoxWriteAccountingTests`, `TransactionWriteAttributionTests`, `SqliteValueBoxWriteAccountingTests`, `DiskWriteAccountingTests`.
- Lean sync core on by default (2026-12-16): upstream's resolver reads an absent `ios_lean_sync_core` as off; ours reads it as on (`leanSyncCoreOnWhenKeyAbsent` in `LeanSyncCoreSwitch.swift`). The server key off, an unrecognised value and Debug Settings' Off still force the old path. Sync: keep that one constant and `testAnAbsentKeyIsOn`/`testTheDefaultResolution` when upstream changes the switch.
- Message context menu: no "Send Logs" item on media messages (upstream shows it while logging is on); Settings > Send Report covers it.
- Animated stickers tick from the shared display link (one tick per refresh, rate hint 30 or 60, half rate in Low Power Mode and under thermal pressure with frames dropped to keep the speed); upstream runs one timer per sticker. Debug Settings switch back to the timer. The sticker renderer defaults to the CPU path; GIF panel link at 30 Hz; Debug switches for sticker clock, IOSurface contents, hardware VP9, GIF hardware decode and the Metal options.
- CPU stickers (`SoftwareAnimationRenderer`): untinted frames are shown as pooled 32BGRA IOSurface buffers carrying the bitmap's pixels and colour space (since 9d87a2012; 1b8de3d2d first made them 420v+alpha, which were wrong in colour and are gone) (`SoftwareAnimationSurfaces.swift`, switch `SoftwareAnimationSurfaceSettings.usesSurfaceContents`) instead of a new CGImage per frame; upstream makes a bitmap per frame. A playing sticker keeps 3-4 BGRA surfaces (about 35 MB for 20 playing 384 px stickers), trimmed when the app goes to the background or on a memory warning. `render(in:)` of the surface layers (`SurfaceSnapshotLayer`, `dctRenderWithImageContents` in the emoji layers) draws a CGImage of the surface, on the main thread only, and works through a parent layer's `render(in:)` too (tests). Sync: conflicts likely in `SoftwareAnimationRenderer.render`/`displayFrame`; `currentFrameImage` is now computed.

### iOS session storage (9e681005b)
- What changed. The owner enrols the container in Keychain and encrypts the account snapshot, login tokens
  and Postbox keychain table. A successful migration removes the old file key. A new phone needs its own login.
  In bec0fb9e2 a dedicated Keychain group excludes Broadcast Upload, the owner verifies SQLCipher enrollment
  before extensions may open the profile, and MtProtoKit uses secure coding for stored session objects.
  As of c3943d7c5, new iOS media use system Data Protection. Profiles with a MediaBox encryption marker can
  still read older encrypted files. ImageIO and AVFoundation use range reads. When the device key is missing,
  the user can confirm starting a separate profile. The old files stay in an excluded sibling directory.
  The protected owner checks for surviving account directories before a fresh-install reset (02e1b7920).
  Honor the storage-path and readable-path distinction when importing new media consumers.
- Why. A copy of the app group should not be sufficient to reuse an authorization.
- Where. TelegramCore AccountManager/SessionStorage.swift and AccountManagerImpl, Postbox ValueBox,
  SqliteValueBox and KeychainTable, PasscodeCore, AppDelegate, Share, Widget, Siri and Notification Service.
- Upstream applicability. The row and file protection interfaces are reusable. Enrollment and shared Keychain
  policy depend on the app and its entitlements. Mac Direct, MAS and Share opt into the same file and row
  interfaces through sec/mac-session-protection after the core bump. Mac retains its own media key provider.
- Sync. Keep every caller on the protected parameters, including the Siri snapshot read. Check
  tools/dev/tests/test_session_storage.py, SessionStorageTests and SessionRowTests. See docs/passcode.md for
  release checks. Do not run an older binary against a migrated container.

### Кадри інтерфейсу та матеріали

- `DisplayLinkAnimator`, `AnimationTickWindow` і `ListViewImpl` (223364125) використовують контекст сцени й пасивну підказку на час інерції. На iOS 26 такт створює дисплей сцени, бо `UIWindowScene.displayLink` доступний з 27. Звичайний CADisplayLink потрібен до появи сцени або коли система не повернула такт. CoreList зберігає власну фізику.
- У `GlassBackgroundComponent` і `StaticGlassBackground` (3cb06797f) зміни радіуса не замінюють матеріал. Ключ враховує стиль, видимість і взаємодію. Кеші обмежено 3 і 4 МіБ за байтами пікселів. Перший непрогрітий ресурс читається синхронно для повного першого кадру. На iOS 26.0 для прихованого скла залишається попередня заміна ефекту, з 26.1 використовується nil.
- `SlowmodeCountdown` (fa5bc03ba) зберігає обидва правила округлення у панелі введення. `GenerateImage` та `ComponentFlow` (d6ab0fae1) використовують SDR і враховують масштаб, стиль і контраст при повторному малюванні.
- UIClock і UIHitch (223364125, eea89df5c) доповнюють наявну діагностику без додаткового такту. Аналізатор для обох клієнтів читає тільки числові поля.
- Зміни локальні для Nanogram. Після синхронізації перевірити DisplayTests, GlassBackgroundComponentTests, StaticGlassBackgroundTests, ComponentFlowTests, ChatTextInputPanelNodeTests, CrashReportingTests, `tools/dev/tests/test_ui_timing.py` та сценарії з [профілювання](docs/profiling.md).

### Малювання UIKit і масштаб вікна

- Display, CoreList і вузли списків (2794f1536, b23f02aa9, 3466a952b, 70f911359, 52808e671, 46229de1b, 082788416) беруть частоту і розміри дисплея сцени. DisplayScaleSnapshot передає фоновому коду числові метрики вікна або вбудованого інтерфейсу. До реєстрації розміри нульові, частота за замовчуванням 60 Гц (17a606ae0, f079b9c3f).
- Захоплення екрана (f1662c522) відстежується за ознаками контролера. Перевірити ScreenCaptureDetectionTests та початок і завершення запису екрана під час показу чату або галереї.
- Спільний Swift-рендерер охоплює знімки чату, маски та редактор. Розширення не залежать від Display і мають спільний ExtensionAvatarRenderer (e94d2351d, 9369b0353, 9524808e5, 5d49d564a, 7b0d15210). Для SwiftMath зміна 405ad857b документована у VENDOR.md. На Mac використовується те саме дерево SwiftMath і GraphCore.
- Зміни UI залежать від компонування Nanogram. Після імпорту upstream перевірити DisplayScaleSnapshotTests, StandardImageRendererTests, PhysicsScrollEngineRefreshRateTests, MediaEditorGradientImageTests, тести аватарів трьох розширень та відображення кольорів sRGB/P3. Зіставити записи кадрів звичайного і сповільненого гортання на двох дисплеях.

### Растеризація Objective-C та повторний аудит

- У LegacyComponents TGRenderImage завершує контекст після синхронного блоку, зберігаючи масштаб і непрозорість. Зображення для медіа, камери й панелей використовують той самий механізм (8dd2ad7d8, 55161c145, 269715034, 3519294b3, 44727732f, 8cc91c459, 7b413cd9a, 4f986d38c). LegacyComponentsGlobals отримує дисплей та ознаки Duo від Display через LegacyUI (17a606ae0). У галереї синхронний запит кадру залишається тільки для переходу, який має повернути точний поточний кадр одразу.
- AsyncDisplayKit зберігає скасування до створення UIImage. FastBlur використовує явні буфери BGRA, обмежені 33 554 432 пікселями. SVG перевіряє розміри до виділення пам'яті (7ca1340b5, 503b29ce0). Оновлено метрики UIKit та тестові середовища (1e569912f, b89ad4a22).
- Перевірити фактичний простір кольору з DrawingContextColorSpaceTests (d979ec6e6), JPEG з MozjpegBindingTests, поворот із LegacyComponentsTests, попередній перегляд після кількох швидких змін обрізання, блокування без знімка й ранній запуск (05bee428c, 3cad67de2). Після оновлення upstream перевірити повернення ручних пар графічних контекстів. Міграція придатна для upstream, підтримка двох дисплеїв Duo враховує особливості Nanogram.

### Камера й кадри редактора

- У PGCamera і PGCameraCaptureSession (7746fa567) застосовуємо [підтримуваний кут AVFoundation](https://developer.apple.com/documentation/avfoundation/avcaptureconnection/videorotationangle) окремо від дзеркальності. Метод повороту відносно заданої орієнтації з’явився в iOS 27. На iOS 26 координатор повертає кут горизонту, а для іншої запитаної орієнтації кут залежить від камери. TGCameraController стежить за геометрією сцени. Внутрішні перевірки дозволу повороту залишаються для вкладок редактора.
- TGPhotoEditorController і TGMediaAssetImageSignals (8ca87be9d) використовують [асинхронний запит кадру](https://developer.apple.com/documentation/avfoundation/avassetimagegenerator/generatecgimageasynchronously%28for%3Acompletionhandler%3A%29). У TGMediaVideoConverter [завантажуємо доріжки](https://developer.apple.com/documentation/avfoundation/avasset/loadtracks%28withmediatype%3Acompletionhandler%3A%29) перед читанням трансформації. Лише для анімованого фото розтягуємо доступну частину BlankVideo.m4v до запитаної тривалості.
- Вибір камери й асинхронне завантаження придатні для upstream. Облік Duo та підключення вікна залежать від Nanogram. Після синхронізації перевірити MainWindowScreenTests, LegacyComponentsTests, test_camera_rotation.py та тест en-US у RichTextEditor (a25deb934). Зіставити записи передньої і задньої камер у чотирьох орієнтаціях, швидке перемотування з виходом, експорт фото на 3 і 6 секунд та запуск розширення без сцени. Порівняти затримки кадрів, час CPU й енергоспоживання на тому самому пристрої за [настановами Apple](https://developer.apple.com/documentation/xcode/improving-your-app-s-performance).
