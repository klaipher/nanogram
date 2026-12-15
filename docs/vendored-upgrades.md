# Upgrading vendored libraries (FFmpeg, SQLCipher)

### Upgrading FFmpeg (a submodule since the shared-libraries plan W1.1)

`submodules/ffmpeg/Sources/FFMpeg/ffmpeg-9.1` is the `nanogram` branch of klaipher/FFmpeg (one branch, one pin, shared with the Mac and Android); the Nanogram patches below are commits on that branch, not edits in this tree, and the fork's `NANOGRAM-CHANGES.md` lists them. To upgrade: build a new series on the official release tag there (re-apply the patches still needed, add the backports, drop what the release already has), then merge the old `nanogram` head into it with `git merge -s ours`, so the old series stays reachable and `nanogram` moves forward without a force push (never force-push it: every app pin points into its history). Move all three pins the same day, then do the edits below. The directory name is `ffmpeg-<ver>` because `build-ffmpeg-bazel.sh` opens `ffmpeg-$FFMPEG_VERSION` and the Mac `build.sh` autodetects `ffmpeg-*`: a release moves the submodule (`git mv`, rename its `.gitmodules` section, keep url, branch and `shallow`), and the path also changes in the `tools/dev/tg` source sentinel, the `lib ffmpeg` line of `docs/mac-core-paths.txt` (identical in the Mac repo) and the manifest in `shared/`; the version in `tools/dev/native/native-libs.json`. Merging the move into an existing checkout leaves the old directory behind (git cannot remove a submodule directory that still has files): after `tg setup` (`git submodule update --init`), check that `git ls-files submodules/ffmpeg/Sources/FFMpeg/ffmpeg-<old>` (this round `ffmpeg-9.0.2`) prints nothing, then delete that leftover directory, because the `Sources/**/*` BUILD glob and the native-libs `ffmpeg-*` probe would otherwise read it (`check_native_libs.py` reports a glob with several matches as drift). The same applies to the Mac's nested `submodules/telegram-ios` copy.

Since n9.1 `ffbuild/version.sh` reads the release version from a root file named `FF_VERSION`, not `VERSION` (upstream 72e5fc4b80 renamed it because it clashed with the C++ `<version>` header); the fork carries `FF_VERSION` and no `VERSION`. Without the file a git checkout reports a commit hash as its version. Our iOS scripts read neither file (`native-libs.json` checks the tree's `RELEASE`); Android's `build_ffmpeg.sh` and the Mac version test read `FF_VERSION`.

FFmpeg is built from source by the `libffmpeg_build` genrule in `submodules/ffmpeg/BUILD`. Moving to a
new release needs two edits in that file (7.1.1 → 8.1.2, done 2026-08-01, was a two-line change;
8.1.3 → 9.0.2, done 2026-10-31, needed only the version; 9.0.2 → 9.1, done 2026-12-06, needed only the
version there), plus the path edits listed above and the local patches on the fork branch:
`libavformat/mov.c` resets `sc->stsd_count` before allocating and after freeing the
stsd extradata arrays; `libavcodec/videotoolbox.c` (marked "Local patch (Nanogram)") writes only the
chroma location when VideoToolbox already tagged the frame with the colours FFmpeg would set (the full
rewrite plus read-back was 0.74 s of IOSurface IPC per device session), and skips
`VTDecompressionSessionWaitForAsynchronousFrames` once the synchronous decode has delivered its frame;
`libavcodec/libopusdec.c` adds the `osce_complexity` and `osce_bwe` options.
`UniversalMediaPlayerTests` (`FFMpegVideoToolboxAttachmentTests`) pins the resulting attachments.
Find them in the fork's `NANOGRAM-CHANGES.md`, or by diffing `nanogram` against the release tag:

1. **`FFMPEG_VERSION`** — the version the genrule builds. `build-ffmpeg-bazel.sh` takes it as
   `$5` and derives `$SOURCE_DIR/ffmpeg-$FF_VERSION`.
2. **Prune `ffmpeg_header_paths`** of headers the new release removed. That list doubles as the
   genrule's declared `outs`, each `cp`'d twice (to `Public/` and `Public/third_party/ffmpeg/`), so a
   header that no longer exists **hard-fails the build**. 8.x dropped `libavcodec/avfft.h`
   (deprecated lavc 60.25.100, removed in FFmpeg 8); nothing here uses the avfft API. 9.0 and 9.1
   removed none of the listed headers (`avconfig.h` and `ffversion.h` are generated, not in the tree).

The simulator (`ios_sim_arm64`) builds the `release` variant like device, so simulator profiles are
representative; only `darwin_arm64` still uses `debug` (`--disable-optimizations`).

Two non-obvious things when surveying for breakage:

- **App consumers are guarded lower-bound only** (`#if LIBAVFORMAT_VERSION_MAJOR >= 59`, and its
  `< 59` complement), so removed APIs sit in dead branches and majors can climb freely — 9.1 is
  lavc/lavf 63, lavu 61, swr 7. That is why `avcodec_close`, `swr_alloc_set_opts` and
  `av_get_default_channel_layout` still appear in `FFMpegBinding/Sources/*.m` and
  `tgcalls/group/{AudioStreamingPart*,VideoStreamingPart}.*` despite being gone from FFmpeg 8.
- **Don't validate configure component names by grepping `configure`** — it derives them at runtime
  from `libavformat/allformats.c` and `libavcodec/{allcodecs,parsers,bitstream_filters}.c` /
  `hwaccels.h` (`extern const FFOutputFormat ff_<name>_muxer;`). Always control-diff the result
  against the outgoing version, because several names in the flags (`libopus` demuxer/parser, `mp3`
  parser, `libvpx_vp9` encoder) have always been inert and otherwise read as a fresh regression.

The `pkg-config` shim in `Sources/FFMpeg/` strips version qualifiers and always answers `--exists`,
so `require_pkg_config "dav1d >= 1.0.0"` cannot fail on version — only the wrapper's compile against
the vendored headers can. Verification is the full `Make.py build` (there is no isolated smoke
build); afterwards confirm `bazel-bin/submodules/ffmpeg/Public/libavutil/ffversion.h` actually reports
the new version rather than trusting a cache hit. Note that a header dropped from the list lingers
under `bazel-bin/.../Public/` — bazel does not delete undeclared outputs, so check its mtime before
believing it is live.

### Upgrading the vendored SQLCipher

`submodules/sqlcipher/amalgamation` is the klaipher/sqlcipher-amalgamation submodule (branch `nanogram`; one `sqlite3.c`
plus the three public headers; upgrade it in that repository, then move the three pins), not the source tree. Now
SQLCipher 4.22.0/SQLite 3.55.0 (from 4.4.2/SQLite 3.33.0, first upgraded on 2026-09-22; 4.21.0 → 4.22.0 on 2026-12-16, SQLite 3.54.1 → 3.55.0; 4.20.0 → 4.21.0 on 2026-12-06,
SQLite unchanged), which picked up the upstream WAL-reset corruption fix (SQLite 3.51.3) that matters because the app
and the notification extension write and checkpoint the same WAL database.

A SQLCipher release archive does not ship the amalgamation. The regeneration runs in the fork, not by copying files
into this repository: `tools/generate-amalgamation.sh <sqlcipher checkout> [dest]` there runs `configure` with the
documented CFLAGS (codec, CommonCrypto, `SQLITE_EXTRA_INIT`, `SQLITE_EXTRA_INIT_MUTEXED`, `SQLITE_EXTRA_SHUTDOWN`) and
`make sqlite3.c sqlite3.h` in a checkout of the release tag (needs `tclsh`), then copies `sqlite3.c` and the three
headers (`headers/sqlcipher/`) into the fork. The configure flags do not bake into the amalgamation; every feature is
still selected by the `-D`s in `BUILD` and `Package.swift`. Then check `sqlite3.c` for `#define SQLITE_VERSION` and
`CIPHER_VERSION_NUMBER` rather than trusting the archive name, update the fork's `SHA256SUMS` and `tools/verify.py`, and
run `python3 -I tools/verify.py` there. The fork's README has the compile flags per app (Android builds it without the
codec, as plain SQLite).

Non-obvious points:

- **Since SQLCipher 4.6 `sqlcipher.c` `#error`s** unless `SQLITE_EXTRA_INIT=sqlcipher_extra_init`,
  `SQLITE_EXTRA_SHUTDOWN=sqlcipher_extra_shutdown`, `SQLITE_THREADSAFE` in {1,2} and
  `SQLITE_TEMP_STORE` in {2,3} are all defined. Since 4.21.0 it also takes
  `SQLITE_EXTRA_INIT_MUTEXED=sqlcipher_extra_init` (strongly recommended: SQLCipher's setup then runs under
  `sqlite3_initialize()`'s mutex, so a connection opened on another thread cannot reach the codec first) and
  `#error`s on `_MUTEXED` without `SQLITE_EXTRA_INIT`, so both are defined. `BUILD` and `Package.swift` carry
  them all; keep the two in sync.
- **Keep the amalgamation pristine.** The 2021 copy carried a hand edit that normalised SQLite's
  `MIN`/`MAX` macros to the `<sys/param.h>` spelling so clang's `-Wambiguous-macro` stayed quiet
  under `enable_modules`. That is now `-Wno-ambiguous-macro` in `BUILD` instead; do not re-patch.
- **Behaviour changes that touch `SqliteValueBox`:** `PRAGMA cipher_memory_security = OFF` is a
  no-op (memory security can only be turned on); `PRAGMA key` on a connection that has already
  decrypted a page is ignored with a log line, so re-keying means opening a new connection (which
  the value box already does); a keyless `PRAGMA cipher_plaintext_header_size` is still a silent
  no-op and only `cipher_default_plaintext_header_size` applies before `PRAGMA key`.
- The `-W#warnings` suppression is for `"gethostuuid() is disabled."`, which the amalgamation
  emits on iOS. A `clang -fsyntax-only` pass with the `BUILD` defines is a 1-second smoke check.

**Self-heal policy in `SqliteValueBox`** (2026-09-22, tested in
`Postbox/Tests/SqliteValueBoxRecoveryPolicyTests.swift`): the app and its extensions share one
WAL database, so deleting it to recover is only ever done by the owning read-write connection
(`removeDatabaseOnError` is folded with `!isReadOnly && !isTemporary` in `init`), always as the
whole `db_sqlite` + `-wal` + `-shm` set (`removeDatabaseFiles`), and never on a transient result.
`SQLITE_BUSY`/`LOCKED`/`IOERR`/`CANTOPEN`/… from the schema probe are not a verdict about the
file: the probe returns `.unavailable`, lock contention (`BUSY`/`LOCKED`/`PROTOCOL`) is retried
exactly once (each attempt already waits the 5 s busy timeout), and then the owner crashes
without touching files while a non-owner reports no database. The crash is deliberate: the owner's
`.error` result is mapped to a permanent `.upgrading(0.0)` by `accountWithId`, so returning nil
would hang the launch screen. Probe results (busy, disk full, I/O) never
feed a deletion fallback: those clear on relaunch or when space is freed, and deleting the account
database is not a recovery. The one valve is on a failed `sqlite3_open_v2` (`Database.open`): the
owner records the failure in `db_sqlite-open-failures` and wipes on the third consecutive one, but
only for errnos deleting could fix (EISDIR, EIO, unknown); EPERM and EACCES (data protection
before first unlock), descriptor exhaustion, out of memory and disk full never advance it, and a
successful open resets it. The same fold gates in-place reencryption
(`forceEncryptionIfNoSet`): a non-owner never rewrites the live file. Deleting `db_sqlite` alone
was the mechanism behind repeated "Corrupted DB at step, dropping": the relaunched app shared the
extension's still-mapped `-shm` with a different WAL file. `.tempkey` creation in `BuildConfig.m`
is serialized across processes with `flock` on `.tempkey.lock` for the same reason (two generators
would each key a database with material only one of them persisted).
One exception to delete-and-crash: `SQLITE_CORRUPT_VTAB` (extended code only) from an FTS5 statement makes
the owner rebuild that full-text index once per connection instead of deleting the database; plain
`SQLITE_CORRUPT` keeps the old policy (`SqliteValueBoxConnectionTests`). `releaseMemory()` never
checkpoints: it runs on entering the background, where a checkpoint's locks and syncs risk 0xdead10cc.
