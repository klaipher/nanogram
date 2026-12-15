# Main-thread and composer hot paths

## Main-thread and composer hot paths (2026-11)

Invariants the compiler does not check; each has a test.
- **Composer height measure** (`ChatInputTextView.textHeightForWidth`): with unchanged width/right inset the
  measure stack replaces only the edited range (`replaceChangedRange`) instead of a full relayout. Anything whose
  layout depends on a *neighbouring* paragraph must take the full path: block quotes do (paragraph spacing reads
  the previous/next character), so `replaceChangedRange` returns false when either string has one. A new
  attribute with that kind of dependency must be added there. `//submodules/TelegramUI/Components/Chat/ChatInputTextNode:ChatInputTextNodeTests`
  compares heights against a full relayout.
- **Rich rendering** (spoiler dust, custom-emoji overlays) runs once per text change: while
  `ChatInputTextView.isHandlingTextChange` (inside `textViewDidChange`) `updateRichRendering` only marks itself
  pending and runs from `didHandleTextChange`. It must stay a pure function of the current text and layout.
- **`refreshChatTextInputAttributes`** compares the rebuilt string with the storage after undoing the storage's
  font substitution (`NSOriginalFont`); only a real difference strips and re-adds the attributes.
- **Draft link detection** is `ChatInputUrlDetector.shared` (TextFormat): per-line cache (a link never spans a
  newline), last-text memo. `ChatInterfaceState.withChangedInputLanguage` returns nil for an unchanged language,
  and the controller then skips the presentation pipeline.
- **`AccountContext.animatedEmojiStickerKeys`** is the cached `Set` of `animatedEmojiStickersValue.keys`; never
  build that set per keystroke.
- **Premium-lock blurred badge** (`DCTMultiAnimationRendererImpl`): made on the frame-loading queue for the first
  target with a `blurredRepresentationTarget`; main only assigns it.
- **Profile list tabs**: `PeerInfoListRowLayout` skips relayout of a row for unchanged size/insets; a row's
  message item only changes in `bind`.
- **Touch-down** (`keyboardGestureStart`, WindowContent): the first-responder tree walk runs only while the
  keyboard is up.
- **Debug Settings** entries are built by `debugControllerEntries(environment:...)`; ids must increase in append
  order or ItemList traps. `//submodules/DebugSettingsUI:DebugSettingsUITests` checks every combination and that
  settings stored by older builds (keys of removed switches) still decode.
- **Send Report** is the only log export (Debug Settings, Settings, the post-crash prompt, the chat menu's Send Report with
  `info/message-info.txt`). It goes through `presentDebugLogExport` (`DebugLogExport.swift`): "Via Nanogram…" (a chat the
  user picks, with a caption naming build, OS and device), "Via Email…" (share sheet without a Mail account or over 20 MB),
  "Other Apps…". Nothing is sent to a fixed chat or bot; `DebugLogExportTests` scans the module's sources for that.
  One export runs at a time (`DebugLogExportGate`), shown as a native alert with a text progress bar and Cancel. The
  zip (`nanogram-report-ios-<build>-<yyyyMMdd-HHmm>-<model>.zip`) is written as a stream by `debugReportWriteArchive`
  with the in-tree `SSZipArchive` instance API on a `.userInitiated` serial queue: files go from where they live into
  the archive (text logs through the byte-level masking of phones, emails and push tokens, one file in memory at a time),
  no staging copy, no cap on raw bytes. Only the compressed archive is capped (200 MB), newest first (critical logs
  rank above text logs older than 7 days, old CPU profiles last); the README lists per part the count, raw and zipped
  size, date range, "Log to File: off, newest text log is <date>" and anything left out. A chat send references the
  prepared file by path (`LocalFileReferenceMediaResource`, never read on main) and keeps its directory until the
  message has left. Crash Logs stays as a viewer, Collect CPU Profile as an action that makes data.
- **MetricKit**: `CrashReportCollector` keeps metric/diagnostic reports in `MetricReportStore`
  (`Library/Application Support/CrashReports/MetricKit`, deduplicated by content, bounded), via `MetricManager` on
  iOS 27+ and the MX payloads on iOS 15-26; crash diagnostics still feed `CrashReportStore` from MX on all
  versions. Nothing is uploaded; Send Report is the only way out. Each kind (metrics, diagnostics) has its own quota of 30 files / 4 MB, so daily metrics never evict diagnostics; the crash store keeps 30. Host test:
  `//submodules/CrashReporting:CrashReportingTests`.
- **Signposts**: `PerformanceSignposts` (Display) intervals `chatHistoryEntriesForView` and `composerKeystroke`.
- **Chat open: defer non-visible setup** (always on; the Debug Settings switch was removed 2026-11-08, main app only).
  `ChatControllerImpl` creates `openSetup` (`DeferredSetup`, SwiftSignalKit) in `init` for standard, non-previewing chats only. The
  setup submitted through `openSetup.run` runs from `viewDidAppear` on the next main-queue
  turn: nameColor, botCallbackAlert, audio/video recorder, typing/sticker/recording activity (init); translation host (iOS 18),
  send-as list, network-speed notices, `GlobalControlPanelsContext` and its state subscription (`loadDisplayNodeImpl`). Anything
  that can change the first frame (presentation data, content data, history, sticker/download settings, read state, network title) stays
  synchronous. Attribution signposts (category Performance): `chatInit` (whole init) with `chatInitInteraction`,
  `chatInitDisplayNode`, `chatInitReloadLocation`, `chatInitPresentationData`, one `chatInitDeferrable` per deferrable item,
  `chatInitDeferredSetup` (the flush) and `chatFirstLayout`. Tests: `//submodules/SSignalKit/SwiftSignalKit:SwiftSignalKitTests`
  (`DeferredSetupTests`).
- **Chat open: prewarm wallpaper pattern** (always on; the Debug Settings switch was removed 2026-11-08).
  `WallpaperPatternPrewarmer` renders the chat wallpaper's pattern on a utility queue into the pattern cache 3 s after the root
  controllers exist (and after wallpaper changes), under the key and with the draw arguments the chat uses, so the first chat open takes
  the cache-hit path (~36 ms less on main). iPhone, pattern wallpapers only. Test: `//submodules/WallpaperBackgroundNode:WallpaperPatternPrewarmPlanTests`.
- **Chat-scroll features** (always on; the Debug Settings switches were removed 2026-11-08): prepare row layout ahead and
  reuse row views. A prepared row is used only for an exactly equal `ChatRowPrepKey`; `ChatControllerInteraction`
  properties that a row's layout reads must keep the `rowPrepEpoch` `didSet` (a new such property needs it too). A row view
  type is pooled only when it overrides `supportsRowReuse` and `prepareForRowReuse` and its ledger test passes. Details:
  `docs/chat/corelist-chat-history-backend.md`.
