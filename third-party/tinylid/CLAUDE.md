# tinylid

Our spoken language identification (Rust, a 4-bit Whisper-tiny encoder; upstream `https://github.com/dkaraush/tinylid`,
in-house), the submodule `tinylid/` from our fork `https://github.com/klaipher/tinylid` branch `nanogram`, built from
source by `BUILD` (no cargo). The composer's dictation
and on-device message transcription use it to pick the language, and to correct the pick, for every language:
`submodules/TelegramUI/Components/Chat/ChatInputDictationEngine` (`TinyLIDModel.swift` is the Swift side of
`tinylid/include/tinylid.h`).

- **Pinned:** klaipher/tinylid `nanogram` `4dd2ba3f` (branch r1215/core237 until it is on `nanogram`) = upstream `5fea3f0`
  (Telegram-Android 13.4.4's pin; Telegram-iOS 13.5 pins `dc720ee`) + our Accelerate commit `3e258cf` + one more code
  commit, the host classifier (`tinylid_predict_with`, Telegram for macOS 13.5.0's one tinylid patch, taken as a commit
  so the build applies no patch to a copy) + the fork's records commits (own `CHANGELOG.md` and `NANOGRAM-CHANGES.md`;
  manifest `shared/shared-libraries.json` `kind: fork`). **No patches here:** the build compiles the fork's sources as
  they are. `dc720ee` itself (2026-11-23, the guide of 2026-11-24): **59 languages and `other`** (60 classes; the guide
  says 58), and **`tinylid_restrict`** (`TinyLIDModel.restricted(_:to:)`: a language outside the list given gives
  its probability to its closest listed one, Ukrainian with only `ru` counting as Russian, else to `other`; for the
  user's own speech only; `TinyLibrariesTests.testRestrictingFoldsUkrainianOntoRussian`). The model ships gzipped
  (`tinylid/tinylid.bin.gz`, 3.87 MB; the tests unzip it, `TestResources.tinylidModelURL`). The classes now include
  Polish and Arabic, which v12 heard as `other` (tests that assumed so were updated). Before: `68b7c9d` (2026-11-12),
  v12, 15 languages and `other`; the history below is v12's.
- **Build flags:** as `third-party/tinyasr` (its `CLAUDE.md` and `BUILD` explain them; its "Build flags, measured"
  covers tinylid too: no flag changes its speed except opt-level s, 4x slower); features `std` + `c-api` +
  `accelerate` ("Accelerate" below).
- **Memory:** the 4-bit weights are dequantized to f32 at load: 36-37 MB resident for the 4.4 MB file (host
  footprint, 2026-12-02), plus ~6 MB more during a 5 s check (the pass's buffers, 36 MB allocated per check). Keeping
  them 4-bit would need int8 kernels in tinylid (upstream work; results would change).
- **Model (v12, until 2026-11-24):** `tinylid/tinylid.bin` (4.43 MB; now `tinylid.bin.gz`, exposed as `:model` for
  the engine's host tests; no build embeds it, the app downloads the server's copy). v12 has **15 languages and `other`**: de, en, es, fa, fr, it, ja, km, ko, pt, ru,
  uk, uz, yue, zh. v7 (the pin before) had 125 and `nospeech`.
  - **`other`** is any language outside the 15. The dictation counts it as the first candidate tinylid has no class
    for (Arabic for en/ru/ar, `DictationLanguageChoice.effectiveScores`), and message transcription sends it to the
    server.
  - **No silence class:** 3 s of silence came out `uz` 0.53. Only Silero VAD decides what is speech; tinylid hears
    only what it passes.
  - **Neighbours it can't tell apart** (Tajik from Persian, Kazakh or Kyrgyz from Uzbek) come out as the pack
    language; accepted for now (spec 2026-11-16, decision 12).
- It reads only the first 30 s of the audio it is given. `exact = 1` pads to 30 s as in training, which is a fixed
  cost; the dictation uses `exact = 0`.

## Timings (host, Apple M5 Max, single thread, `TinyLibrariesTests.testTimings`)

| audio | `exact = 0` | `exact = 1` |
|---|---|---|
| 2 s | 19 ms | 372 ms |
| 10 s | 123 ms | 468 ms |
| 30 s | 456 ms | 468 ms |

A check cost about 15 ms per second of audio on the host with the NEON kernel; with Accelerate ("Accelerate" below)
about 2 ms (9.2 ms for 5 s, 99 ms for 28.7 s). The dictation re-checks a growing window for its first 30 s, which is
why overdue checks collapse into one, then the latest 30 s at each pause after new speech (the owner, 2026-12-03; the
engine's `CLAUDE.md`, Dictation).

## Accelerate (in the fork since 2026-12-03)

85% of a pass is matrix multiplies (a profile, 2026-12-02). With the cargo feature `accelerate` (Apple targets only)
they run on Accelerate's `cblas_sgemm`, which Apple executes on the CPU's matrix unit (AMX from A13 / M1, SME on
M4 / A18 class): at tinylid's shapes 14-17x the NEON panel kernel single-threaded (98 -> ~1500 GFLOP/s).

- **Code:** the fork's one code commit, `3e258cf` on `dc720ee` (`src/kernels/accelerate.rs`, the panel kernel cfg'd off).
  `BUILD` enables the feature and links `Accelerate.framework` (upstream's crate has no such feature: there the flag is
  a no-op, byte-identical archive).
- **Checked at `3e258cf`** (2026-12-03, rustup 1.99.1): `cargo test --release --lib --features accelerate` 5 passed; an
  `aarch64-apple-ios` staticlib built as `BUILD` builds it exports the 7 Apple functions of `tinylid.h` and references
  `_cblas_sgemm` (`third-party/tinyasr/CLAUDE.md` "Accelerate" has the commands).
- **Measured** (M4 host, one thread, the app's flags; best of 3-5): a 5 s check (`exact = 0`) 54 -> 9.2 ms, 28.7 s
  475 -> 99 ms, `exact = 1` on 5 s 390 -> 78 ms; load 10.4 -> 8.6 ms (no repacking); memory the same (+2 MB during a
  pass). Phones not measured.
- **Results:** max |dp| 2.4e-7 against the NEON kernel over the probabilities of 8 clips, the same top language
  everywhere; not bit for bit.
- **Tests:** `kernels::gemm_tests` (gemm against an f64 reference, both weight layouts, with and without bias; only the
  first m rows read), host cargo, with and without the feature.

## Bumping the submodule

The pin is the fork's `nanogram` branch (`.gitmodules` url and branch, `shared/shared-libraries.json` `kind: fork`), not
upstream's: moving it to an upstream commit would drop the Accelerate commit and fail `check_shared.py` (the pin must be
on `origin/nanogram`).

- **Moving the fork** (as `third-party/tinyasr/CLAUDE.md` "Moving the fork"): a newer upstream pin (a Telegram-iOS sync;
  `tools/dev/upstream-sync` reports whether it is in `nanogram`) is merged INTO `nanogram`, never rebased onto: the
  branch only fast-forwards, so every commit an app pinned stays reachable. Keep upstream's tree plus the Accelerate
  change (`3e258cf`), add the fork's records, push the branch, then move the manifest (`shared/shared-libraries.json`)
  and this pin the same day; re-run `cargo test --release --lib` with and without `--features accelerate` and the `nm`
  check under "Accelerate" above. The pre-push hook's `tools/dev/native/check_accelerate.py` stops a pin that lost the
  Accelerate code (`src/kernels.rs`'s cfg'd module and call, `src/kernels/accelerate.rs`'s `cblas_sgemm`) or a BUILD
  that lost the feature or the framework.
- Then re-run the engine's host tests (see `third-party/tinyasr/CLAUDE.md`) and the candidate measurement in the
  engine's `CLAUDE.md`, and update the commit above.
