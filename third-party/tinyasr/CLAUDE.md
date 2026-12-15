# tinyasr

Our on-device speech recognizer (Rust, Zipformer2; upstream `https://github.com/dkaraush/tinyasr`, in-house), the
submodule `tinyasr/` from our fork `https://github.com/klaipher/tinyasr` branch `nanogram`, built from source by `BUILD`
(no cargo). The composer's dictation and on-device message
transcription use it, instead of Apple's recognizers, for every language a server pack lists:
`submodules/TelegramUI/Components/Chat/ChatInputDictationEngine` (`TinyASR.swift` is the Swift side of
`tinyasr/include/tinyasr.h`).

- **Pinned:** klaipher/tinyasr `nanogram` `99160e98` (branch r1215/core237 until it is on `nanogram`; seven more code
  commits over `3554a0e8` (2026-12-07), below), **library version 7** (TZF7 models, per-model VAD
  thresholds, Silero VAD v5/v6, the `low_cpu` argument), taken by owner decision 5 of 2026-12-07 ("tinyasr library v7 on
  all apps"). It is upstream `5144cc9` (Telegram-Android 13.4.4's pin, merged in `e84f890e`) + our code commit
  `901eb45`, the cargo feature `accelerate` ("Accelerate" below) + the fork's records commits (its own `CHANGELOG.md` and
  `NANOGRAM-CHANGES.md`). Telegram-iOS 13.5 pins `58acbfd` (version 6). Before: `95bf70a` (2026-12-06, version 6);
  `654ded3` (2026-12-03); dkaraush `58acbfd` (2026-11-24), `5a2c076` (2026-11-21, version 3).
- **The macOS 13.5.0 patch set (`99160e98`):** Telegram for macOS 13.5.0 applies seven patches to tinyasr at build time
  (`scripts/telegram-ios-macos.patch`, third-party/tinyasr/patches there): host encoder per file
  (`tinyasr_file_set_encoder`, `tinyasr_encode_own`), faster whole-file passes (VAD in one batch, pieces beside the
  scan, shared-state TDT beam search), whole-file output changes (25 s pieces, 6 s overlap, search bonus 0.2;
  `TINYASR_FILE_LEGACY=1` restores the old output), stage timers (`TINYASR_PROFILE`), `SpeechVad` (a recording's speech
  before its pack is known), the end-of-turn head reusing the greedy search's LSTM state, and a capped piece searched
  beside the scan. We take them as seven code commits in the fork on top of version 7 (one source, no patched copy in
  an app repository), so `BUILD` compiles the fork's sources unchanged. Merged by hand with version 7: the VAD batch
  uses the pack's `vad_on` / `vad_off`; `SpeechVad` (no pack yet) the defaults 0.5 / 0.35. Whole-file output differs
  from before (0003): transcripts of long files can change. Not compiled or run when taken; the crate's unit tests
  (upstream's `:tinyasr_unit_tests`) need an `en-talk.wav` clip we do not have, so they are not wired here.
- **`5144cc9` (live dictation):** the session keeps the last three frozen words. When the second pass has frozen the
  open words and none are left open, stream words within 0.8 s of the last frozen word that repeat those words are
  dropped, as was done before only for the open words; a word of two or more characters that is a prefix of one of
  them, or starts with one, counts as a repeat. A finalised sentence no longer leaves a doubled word or a hanging piece
  ("дума" after "думаешь?") in the live tail. No library test covers it.
- **Why a fork:** the Accelerate commit (owner decision 2026-12-02/03). The earlier decision to keep version 6 was
  reversed on 2026-12-07 (version 7 on all apps). Upstream's `main` moved to version 7 (`890dcd1`, 2026-11-30, by a force
  push of `main` from `8db6027`); the force push did not drop `58acbfd`, which upstream `main` still reaches through the
  merge `e034289`. The fork has exactly one branch with our code, `nanogram`; its `main` mirrors upstream's. Manifest:
  `shared/shared-libraries.json` (`kind: fork`); `.gitmodules` url and branch match it (`check_shared.py`).
- **Moving the fork:** a newer upstream pin (a Telegram-iOS sync; `tools/dev/upstream-sync` reports whether it is in
  `nanogram`) is merged INTO `nanogram`, never rebased onto: the branch only fast-forwards, so every commit an app
  pinned stays reachable (`check_shared.py` checks the pin is on `origin/nanogram`). Upstream's history and ours share
  `58acbfd`, so a plain `git merge <upstream commit>` does it (no `--allow-unrelated-histories`), keeping upstream's tree
  plus the Accelerate change; once the new base contains `5144cc9`, `src/session.rs` takes upstream's text. Then the
  manifest and the pin move the same day; re-run the crate tests with and without the feature and the `nm` checks
  below. `tools/dev/native/check_accelerate.py` (run by the pre-push hook) fails a pin whose `src/kernels.rs` lost the
  `accelerate` module or its call, or whose `src/kernels/accelerate.rs` no longer calls `cblas_sgemm`, and a BUILD
  without the feature or the framework.
- **`58acbfd` (version 6, the 2026-11-24 bump, the guide of 2026-11-24):**
  - TZF4–6 files: a per-language decoder vector (a dialect or script code shapes the output), models without English
    (`fr-de`), each language's writing rules (Chinese timed per character, its own sentence ends `。？！`). TZF1–3 still
    load. New packs: `ar` (`ar` and eleven dialects: `ar-EG`, `ar-Levantine`, `ar-Gulf`, `ar-IQ`, `ar-MA`, `ar-DZ`,
    `ar-TN`, `ar-LY`, `ar-SD`, `ar-YE`, `ar-MR`), `id-ms` (`id`, `ms`), `fr-de` (`fr`, `de`); `TinyLibrariesTests
    .testEveryPackNamesItsLanguages`. Full-context passes 1.5–2x faster; a new `src/pool.rs` (the glob takes it).
  - **No fixed list of languages any more** (`TinyASRLibrary.languages` is gone): the server lists only files this
    version reads, and a pack names its languages, so `SpeechModelCatalog` offers a pack in any language.
  - **A two-language stream can lose one language's text** (seen on the bump, 2026-11-24; **in version 3 as well**):
    English then Russian in one `en,ru` session on the wall clock came back without the Russian half (72 of 217
    characters) or without an English sentence (176), about 1 run in 5 at load, never on the frozen clock. The engine's
    `DictationReplayTests.testAFallbackChangesNothingForEnglishThenRussian` catches it under load (it compares two
    dictations); the target is `exclusive` for that reason. Not fixed in tinyasr (report upstream); the app no longer
    runs a session in several languages (the user: "It is important that we pass only one language to tinyasr").
  - A joined unit extends the previous word's segment (`TinyASRWord.append`): right for Khmer syllables, but a Chinese
    sentence (every unit joined) would be one word for the highlight and the trim. No Chinese pack is listed yet.
- **`5807974` and `5a2c076` (version 3, 2026-11-21 bump):**
  - **A pack names its languages** (TZF3 files; the library knows none of its own): `tinyasr_lang_count` /
    `tinyasr_lang`, `TinyASRModels.languages`. en-ru-uk is `en, ru, uk`, en-es-it-pt `en, es, it, pt`, en-fa `en, fa`,
    en-km `en, km`; **the Uzbek pack `uz` (replacing `en-ru-uz`, no Russian) is `en, uz-Latn, uz-Latin-Russian,
    uz-Cyrl`**: Latin, its "Mixed" (Latin with Russian words), Cyrillic. There is no plain `uz`, and tinyasr ignores
    codes a pack lacks (falling back to all of its own), so tinylid's "uz" must become one of them:
    `TinyASRLanguageCodes` maps a label to the pack's code (the label itself where the pack has it; else the person's
    preference; else the Latin one) and a code back to its label ("uz-Cyrl" → "uz": language events, the current
    language). Since 2026-11-24 the picked variant, else the model's default (Latin for Uzbek; the engine guide's
    "Labels and a pack's codes"); until then Uzbek by keyboard, else Latin. A server record
    listing the scripts reads as "uz" (`SpeechModelRecord.labels`). Tests: `TinyLibrariesTests
    .testEveryPackNamesItsLanguages`, `testUzbekRunsInTheScriptAsked`, `EngineValuesTests.testALabelIsThePacksCode`.
  - **A last word cut off mid-thought ends "..."**: in a pause where the end-of-turn head says the speaker goes on
    (partials), and at the end of a recording whose last sentence it takes as unfinished (a stream's finish, a file),
    which a recording stopped right after the last word often is: the English test clip, one whole sentence, now ends
    "…read a book...". Kept as tinyasr writes it, in dictation and messages (the user, 2026-11-21: "Keep tinyasr's
    '...'").
  - The version-2 files (TZF1, TZF2) still load. The app now asks the server for the version-3 list (`registerClient`
    sends `tinyasr_version()`); a server without a version-3 line serves version 2's, which this library reads.
  - Two C functions more (18, from `5807974`). The threads' spin between steps changed, and live sessions run their
    re-decodes' beam search on the calling thread.
  - **A live stream works harder for its lower latency** (`5a2c076`, `session.rs`; the review of the update, I2): the
    open sentence is re-decoded every 0.32 s of new speech (was 2.5 s), capped by the gap rule at about a third of the
    audio's time, and a sentence's words are final only after 1.5 s more audio and two re-decodes that agree (so they
    stay dimmed longer); a stream's finish and a file's end run one more end-of-turn pass. More CPU and heat while
    dictating, and a switch's replay or a stand-in's catch-up of a long capture takes longer. The host's and the Duo's
    numbers in these guides were measured on `054bd19`; the benchmark (`-tinyasr-benchmark`) measures the new cost.
  - A record's line is its labels' (`SpeechModelRecord.line`), so a version-3 record listing the Uzbek scripts is the
    line of version 2's en-ru-uz: a downloaded en-ru-uz serves until the new file is in, as any update of a line does.
- **`054bd19` (2026-11-19):** multi-threading, below; `c46d0d5` "1.5x faster, 40% less ram usage".
- **`c46d0d5`:** the integer kernel is picked at runtime, `i8mm` (`smmla`), else `dotprod`, else plain NEON (before:
  `dotprod`, else floats); int4 weights stay int4 in memory (~46 MB loaded for a 38 MB model). Nothing to call.
- **`054bd19`, threads (opt-in):** `tinyasr_set_threads(m, n)` (the library's own n - 1 extra threads) or
  `tinyasr_set_parallel_for(m, f, user, n)` (the host's pool), set on the models while nothing runs on them (right
  after `tinyasr_load`); without the `accelerate` feature a file is written to the bit for any n; with it the f32
  products round per row split, and on ru.wav files wrote the same words at 1/2/4/6 threads (a measurement, not
  guaranteed: "Thread count is no longer bit-exact" below). Without either, every call runs on the
  caller's thread. n sets how finely tinyasr splits a step (about four tasks a thread, `par.rs`'s `block_rows`), **not
  how many run at once**: that is the parallel-for's. **The app uses `tinyasr_set_parallel_for` on GCD**
  (`TinyASRModels(threads:)`), with n = the performance cores (`DictationDeviceCapability.tinyASRThreads`,
  `hw.perflevel0.physicalcpu`: 2 on an iPhone, 6 on the M5 Max), set in the models' init, as the header advises for
  Apple, and **runs at most n of a step's tasks at once** (per step: two sessions stepping at once each run theirs;
  `TinyASRParallelism.capped`: `concurrentPerform` over n workers, the
  caller among them, each taking the step's tasks one at a time; the review of the threads change, I1). The header's
  own GCD sample (`dispatch_apply_f` over all the tasks) ran up to 11 at once at n = 2 on the host, on any free core,
  which on a phone means efficiency cores too (`testAtMostThreadsTasksRunAtOnce`). GCD still picks the cores. Why not
  the library's own threads:
  - **QoS:** a pthread doesn't inherit its creator's QoS on Darwin: created from a user-initiated queue it runs at
    `default` (probe, 2026-11-19), and a step waits for its slowest part. `dispatch_apply`'s workers run at the caller's
    QoS (user-initiated → user-initiated, utility → utility). Every caller of tinyasr is user-initiated.
  - **Speed:** the same on the host, uncapped. Alternating in one process, best of 3, at load average 50–64: file mode
    1.8–2.3x with either; streaming 1.0–1.5x with either (its steps are small). Capped at 6: file about 1.45–1.5x,
    streaming about 1.2x. On the iPhone Duo at n = 2 (the engine guide's benchmark): a 30 s file 0.54 s on one
    thread, 0.34 s capped at the same CPU, 0.31 s uncapped at 60% more CPU, which also once held a live push for
    978 ms.
  - A dictation cancels a message transcription when it starts (`LocalMessageTranscription`), so the two rarely run
    together; GCD would let each split its steps, where the library's own threads run one parallel step at a time.
- **A stream's partials depend on the wall clock:** a session re-decodes the open sentence again after twice the audio
  its last re-decode took (`session.rs`), timed by the clock `tinyasr_session_new` is given (NULL: `Instant`). So how
  fast the device is, threads or not, changes the partials a stream writes, though not a file. `TinyASRStream`'s
  `clock: .frozen` (a clock that returns 0) paces re-decodes by the audio alone, for tests that compare streams.
- **Version 3** (`tinyasr_version()`, `TinyASRLibrary.version`, what the app sends for the model list, so the app
  asks for the version-3 list by itself; `TinyLibrariesTests.testVersionIsThree`; 2 from `1e71924` to `054bd19`). Model files are checked when loaded:
  a corrupt one, or one made for another version, makes `tinyasr_load` return NULL with the reason (the library's
  `fileDidNotLoad` then removes it and downloads it again, `maxBadCopies`). Every function accepts NULL and does
  nothing. The API is otherwise unchanged.
- **License:** from `1e71924` the crate and its model files carry GPL-3.0-or-later (`tinyasr/LICENSE`; before, no
  license). It is our own code, so the GPL does not bind the app (the user, 2026-11-21: "It's our own code. GPL does
  not apply."); nothing to settle.
- **`d5765bd` (the previous pin) added three things:**
  - `tinyasr_version()` (then 1);
  - a `beam` for the full-context passes: 4 by default, 1 greedy. The app passes `DictationDeviceCapability.beamWidth`:
    4 with `dotprod`, else 2;
  - an en-ru-uk retrained as TDT with an LSTM decoder (33.4 MB gzipped), which the earlier pin likely can't read.
- **The app passes one language per session or file** (the user, 2026-11-24/25; the engine guide's "Routes"). The
  library takes several (`"ru,en"`): every full-context pass decodes in each and keeps the surest,
  that many times the cost.
- **A pack's languages** are read from the file: TZF3's named codes (version 3, above); before, `lang.K` codes (from
  `en-ru-uz` on), and older files by their count (`d9acbd3` knew only the count, so it would load `en-ru-uz` as
  en-ru-uk).
- **A session in languages its pack lacks** silently runs in the pack's own languages (codes it lacks are ignored):
  `TinyASRStream` and `TinyASRFile` map the labels to the pack's codes first (none: refused) and check
  `tinyasr_session_lang` / `tinyasr_file_lang` against those codes.
- **Words may carry `"join": true`:** written without a space before them (Khmer syllables, each with its own times;
  `TinyASRWord.joinsPrevious`).
- **Build flags** (`BUILD` explains each; measured below, "Build flags, measured"): `-Copt-level=3 -Ccodegen-units=1
  -Cpanic=abort`, no LTO, features `std` + `c-api` + `accelerate` ("Accelerate" below), edition
  2024. `std` is required: without it the crate brings its own allocator and panic runtime,
  which collide with tinylid's. With `std`, `i8mm` and `dotprod` are detected at runtime
  (`is_aarch64_feature_detected!`); `TINYASR_KERNEL=f32|scalar|neon|dot|i8mm` forces a kernel (one the CPU lacks is
  ignored), and `INT8_DOT=0` now means `f32`, not the path of a phone without `dotprod` (that is `neon`).
- **A panic aborts the app.** Model files that aren't valid are rejected with an error (`tinyasr_load` returns NULL;
  `TinyLibrariesTests.testTruncatedModelIsRejectedNotFatal`), but a bug inside the library is a crash.
- **Models** (`tinyasr/models/`, exposed as `:models`, gzipped, listed by name in `BUILD`): `en-ru-uk`,
  `en-es-it-pt`, `uz` (since `5807974`; `en-ru-uz` before), `en-fa`, `en-km` (`.tzf.gz`, 30–35 MB each), `silero_vad.onnx.gz` (every pack needs it) and
  `tinylid.bin.gz`. They are the same files the server lists (`messages.getTranscriptionModels`,
  `docs/superpowers/specs/2026-11-16-tinyasr-server-models-design.md`). **No build embeds them**: the app downloads
  them, and only the engine's host tests read them here (unzipped with the engine's `Gunzip`).

## The archive

- **One archive for all Rust:** `:tinyasr_crate` is tinyasr itself as a `rust_library`; the app links it through
  `//third-party/nanogram-rust:nanogram_rust_archive` (`libnanogram_rust.a`, with the MTProto engine, wallet-engine,
  tlottie and tinylid), and the C API (`tinyasr/include/tinyasr.h`) is the `TinyASR` module. Release builds pass
  rules_rust `lto=fat`, which LTO-s every `rust_static_library`; one archive keeps one std (that BUILD has the
  measurements).
- **No Silero shim any more** (2026-11-17). The dictation finds speech by energy (`SpeechTrim`, the integration guide's
  §5), so our `vad/` crate (`tgvad_*`) is gone. `silero_vad.onnx` is still downloaded: tinyasr runs it inside its own
  sessions.
- **Check after any BUILD change:** `./build-input/bazel-9.2.0-darwin-arm64 build //third-party/nanogram-rust:nanogram_rust_archive`,
  then `nm --no-llvm-bc -gU bazel-bin/third-party/nanogram-rust/libnanogram_rust.a | grep ' T _tinyasr_' | sort -u | wc -l`.
  Expect all 18 functions of `tinyasr.h` (16 before `5807974`'s `tinyasr_lang_count` / `tinyasr_lang`, 14 before
  `054bd19`'s thread setters). Apple's `nm` needs `--no-llvm-bc`
  for Rust 1.98's objects.

## Accelerate (in the fork since 2026-12-03)

tinyasr's f32 products (`Packed`: attention's Q K^T and weights x V, the f32 weights, Silero VAD) and every tinylid
multiply can run on Accelerate's `cblas_sgemm`, which Apple executes on the CPU's matrix unit (AMX from A13 / M1, SME
on M4 / A18 class): at tinylid's shapes 14-17x the NEON panel kernel, single-threaded (98 -> ~1500 GFLOP/s on an M4).

- **Code:** a cargo feature `accelerate` (Apple targets only; other targets ignore it) in each crate, the one code
  commit of our own in each fork over upstream's pins: klaipher/tinyasr `nanogram` `901eb45` (on `58acbfd`; it also
  applies cleanly onto upstream `bcf0eb1`), klaipher/tinylid `nanogram` `3e258cf` (on `dc720ee`). tinyasr's branch also
  carries upstream's `5144cc9` (`ce7e2e1`, above); each fork has records commits on top.
  Upstream could take it as is.
- **BUILD:** `crate_features` of `:tinyasr_crate` / `:tinylid_crate` (the `rust_library` targets the one app-wide
  archive links, "The archive" above) lists `accelerate`, and the objc targets `TinyASR` / `TinyLID` link
  `Accelerate.framework` (`sdk_frameworks`; a `rust_static_library` can't carry a framework to the link). In a fat-LTO
  build every binary that links any wrapper of the archive loads its one object; the release link's `-dead_strip`
  (Make.py `--features=dead_strip`) drops tinyasr's unused code and its `_cblas_sgemm` reference in an executable
  (the app, an extension) and in a framework linked with an exported-symbols list (release TelegramCore, TelegramUI,
  WidgetRuntime: `Telegram/BUILD`, `exported_symbols_lists`). A dylib, framework or test bundle linked without one
  exports every global of the object, so it keeps the whole object and needs libz and Accelerate too
  (`third-party/nanogram-rust/BUILD`, "Frameworks"). After a BUILD change, `nm --no-llvm-bc -u` of
  `libnanogram_rust.a` lists `_cblas_sgemm`. Without the fork commit the feature does not exist and the flag is a
  no-op (archives byte-identical, checked with the Bazel toolchain's rustc on 2026-12-02).
- **Checked at the fork commits** (2026-12-03, rustup 1.99.1 = the app's rustc, scratch target dirs): `cargo test
  --release --lib --features accelerate`: tinyasr 14 passed, tinylid 5 passed. An `aarch64-apple-ios` staticlib of each,
  built as `BUILD` builds it (`cargo rustc --release --lib --crate-type staticlib --no-default-features --features
  std,c-api,accelerate`, no LTO, `-Copt-level=3 -Ccodegen-units=1 -Cpanic=abort -Ctarget-cpu=apple-a12`): `nm --no-llvm-bc
  -gU` lists the 18 `_tinyasr_*` functions of `tinyasr.h` and tinylid's 7 (`tinylid_alloc` / `tinylid_dealloc` are
  wasm only), and `nm --no-llvm-bc -u` lists `_cblas_sgemm` in both.
- **Measured** (M4 host, one thread, `-Ctarget-cpu=apple-a12` as the app, en-ru-uk, beam 4; the scratch benchmark of
  2026-12-02, best of 3-5 runs): 28.7 s of Russian as a file 632 -> 527 ms (i8mm path), 615 -> 503 ms (sdot path,
  A13 / A14 phones), 381 -> 324 ms on 2 threads; a 14.3 s stream in 100 ms pushes 3413 -> 3158 ms (longest push 110 ->
  100 ms); the same transcripts, load time and memory unchanged. tinylid ("Accelerate" in its CLAUDE.md): a pass 5-6x
  faster. Phones not measured: an A13-A17's AMX is slower than the M4's SME, the NEON it replaces is too.
- **Results** agree with the NEON kernels to float rounding (tinylid: max |dp| 2.4e-7 over 8 clips, the same top
  language). On the M4 tinyasr's came out bit-identical; that is not guaranteed elsewhere.
- **Thread count is no longer bit-exact** (found 2026-12-03 by the engine's host suite against the fork build): a
  threaded step splits the f32 products by rows, and `cblas_sgemm` rounds a smaller product differently from the whole
  one (the NEON kernel computed each row the same either way). On ru.wav (en-ru-uk, frozen clock) a stream's
  end-of-utterance probability came out 0.853 / 0.855 / 0.856 on 4 / 2 / 6 threads against 0.857 on one; every word,
  time and other event was the same, and files wrote the same words. A `p` within rounding of 0.5 could end a sentence
  on one thread count and not another. `TinyLibrariesTests.testAStreamOnThreadsWritesAsOnOne` now compares `p` to 0.01
  and its decision exactly (the rest byte for byte); without the feature it is still the same to the bit.
- **Tests** (host cargo, run with and without the feature): tinyasr `kernels::tests::gemm_matches_the_reference`,
  tinylid `kernels::gemm_tests`. The engine's host suite (`ChatInputDictationEngineTests`) against the fork builds:
  the engine's `CLAUDE.md`.

## Build flags, measured (2026-12-02)

M4 host (busy, load 8-35: cycles and best-of-N), the app's toolchain (rustc 1.99.1), the crate built as `BUILD` builds
it (opt-level 3, one codegen unit, panic=abort, no LTO, `-Ctarget-cpu=apple-a12`), driven through the Rust API like
the C API: 28.7 s file (beam 4), 14.3 s stream, tinylid on 5 s and 28.7 s. Every variant gave the same transcripts.

| Variant | tinyasr file | stream | tinylid | Verdict |
|---|---|---|---|---|
| `-Ctarget-cpu=apple-a13` (static dotprod) | -0.1 to -1.4% | -0.1 to -1.6% | 0% | noise: the kernels are picked at runtime and are inline asm; A12 iPads still run iOS 26 |
| `apple-a12` + `-Ctarget-feature=+dotprod` | -0.2 to -1.4% | -2.2 to -2.4% | 0% | noise |
| fat LTO | -0.8 to -1.9% | -0.6% (wall +6.6%) | 0% | load +19% (66 -> 82 ms), and the iOS link with tinylid fails on duplicate std symbols |
| thin LTO | -0.3 to -1.4% | -0.1 to -2.8% | 0% | noise; 3.7 KB less code |
| `-Copt-level=2` | +8 to +12% | | 0% | slower |
| `-Copt-level=s` | +150% | | +295% | 100 KB less code, far slower |

- **Embed-bitcode:** rules_rust already passes `-Cembed-bitcode=no` (LTO unset), so our objects carry no bitcode; the
  std members in the archive do (rustup's rlibs), hence `nm --no-llvm-bc`. The linked binary has no `__LLVM` section
  (checked on an iOS link of both archives).
- **Codegen units:** already 1 (rules_rust forces it when it emits an object file anyway).
- **PGO:** not measured. Feasible only by hand: an instrumented build (`-Cprofile-generate`), a training run, a
  `.profdata` merged by the toolchain's own `llvm-profdata` (Xcode's is LLVM 21, rustc 1.99's LLVM 23: it refuses the
  raw profile), checked in and passed with `-Cprofile-use` through `compile_data`, and redone at every pin bump. With
  64-85% of the time in hand-written SIMD kernels it is unlikely to pay.
- **Memory** (host footprint): en-ru-uk loaded = 58.5 MB for a 38.3 MB file. The app maps the file
  (`Data(.mappedIfSafe)`) and tinyasr repacks the int4 / int8 weights into its kernel layout once, so a load has no
  spike above the loaded size (lifetime peak 59.6 MB). A 28.7 s file pass peaks at 144 MB, a stream at 160 MB (the
  pass's temporaries, the pool's at most 12 MiB). The file is gunzipped once at download (`SpeechModelLibrary`), never at
  load. A stream allocates ~3.6 M times for 14 s of audio (the pool keeps only buffers of 4096 floats and up, and is
  emptied after every push); malloc and page faults are ~2-3% of its time in a profile.

## Timings (host, Apple M5 Max, `TinyLibrariesTests.testTimings`, single thread)

An earlier pin, on a quiet Mac:

| | real-time factor | load |
|---|---|---|
| `ru.wav` (5.15 s), `dotprod` path | 0.066 | en-ru-uk 27 ms |
| same, `INT8_DOT=0` (then the path of a device without `dotprod`) | 0.163 | |

The `054bd19` bump (2026-11-19), old and new pins side by side, `testTimings` alone, 3 runs each one at a time, but on a
Mac at load average 50–70 (runs of one setting spread up to 4x, so only the order holds; re-measure on a quiet one),
best of 3: `054bd19` i8mm (the M5's pick) 0.068, `dotprod` 0.095, plain NEON 0.133; `1e71924` `dotprod` 0.089, floats
0.257.

Run it alone with `--test_filter=TinyLibrariesTests/testTimings --test_output=all --nocache_test_results`, and with
`--runs_per_test=N` add `--local_test_jobs=1`: bazel otherwise runs the N at once and they share the cores.

## Bumping the submodule

Re-run `./build-input/bazel-9.2.0-darwin-arm64 test //submodules/TelegramUI/Components/Chat/ChatInputDictationEngine:ChatInputDictationEngineTests --test_output=errors`
(it loads the real models and transcribes the clips), and update the commit above. Its real-time replays are
sensitive to load: on a busy Mac add `--test_timeout=1500`, and rerun a failing replay alone
(`--test_filter=DictationReplayTests/<name> --runs_per_test=6 --local_test_jobs=1`) before calling it the bump's.
A new model file goes into `BUILD`'s `:models` list by name. The version the app sends is
tinyasr's own (`tinyasr_version()` → `ChatInputDictationModels.registerClient` → TelegramCore's
`setTranscriptionModelsClient`): a bump whose library reads newer model files raises it by itself, and the server
serves a line only to clients at or above the version it started at, so released apps keep getting files they can read.
