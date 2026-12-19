# Upgrading the vendored SQLCipher

`submodules/sqlcipher/amalgamation` is the klaipher/sqlcipher-amalgamation submodule (branch `nanogram`; one `sqlite3.c` plus
the three public headers in `headers/sqlcipher/`), the single source for iOS, macOS and Android, not the source tree;
currently SQLCipher 4.22.0 / SQLite 3.55.0 (generated from the official `v4.22.0` tag). Keep SQLite at 3.51.3 or later:
it carries the WAL-reset corruption fix, which matters because the app and the notification extension write and
checkpoint the same WAL database.

A SQLCipher release archive does not ship the amalgamation. Regenerate it in the fork, not here: its
`tools/generate-amalgamation.sh <sqlcipher checkout>` runs `configure` and `make sqlite3.c sqlite3.h` in a SQLCipher
checkout of the release tag (needs `tclsh`) and copies `sqlite3.c` and the three headers into the fork. The configure
flags do not bake into the amalgamation; every feature is selected by the `-D`s in `BUILD` and `Package.swift`. Then
check `sqlite3.c` for `#define SQLITE_VERSION` and `CIPHER_VERSION_NUMBER` rather than trusting the archive name,
update the fork's `SHA256SUMS` and the versions in its `tools/verify.py`, run `python3 -I tools/verify.py`, and move the
three pins. The fork's README has the compile flags per app.

Non-obvious points:

- **`sqlcipher.c` `#error`s** unless `SQLITE_EXTRA_INIT=sqlcipher_extra_init`,
  `SQLITE_EXTRA_SHUTDOWN=sqlcipher_extra_shutdown`, `SQLITE_THREADSAFE` in {1,2} and `SQLITE_TEMP_STORE` in {2,3} are
  all defined. Since 4.21.0 it also takes `SQLITE_EXTRA_INIT_MUTEXED=sqlcipher_extra_init`, which SQLCipher strongly
  recommends: its setup then runs under `sqlite3_initialize()`'s mutex, so a connection opened on another thread
  cannot reach the codec before the setup finishes. It `#error`s on `_MUTEXED` without `SQLITE_EXTRA_INIT`, so both
  stay. `BUILD` and `Package.swift` carry all of them; keep the two in sync.
- **Keep the amalgamation pristine.** In both Darwin targets, use SQLite's
  `SQLITE_CUSTOM_INCLUDE=sys/param.h` to load MIN and MAX before the fallback
  definitions. Keep ambiguity diagnostics enabled and recheck both module modes.
- **Behaviour that touches `SqliteValueBox`:** `PRAGMA cipher_memory_security = OFF` is a no-op (memory security can
  only be turned on); `PRAGMA key` on a connection that has already decrypted a page is ignored with a log line, so
  re-keying means opening a new connection (which the value box already does); a keyless
  `PRAGMA cipher_plaintext_header_size` is a silent no-op and only `cipher_default_plaintext_header_size` applies
  before `PRAGMA key`.
- The `-W#warnings` suppression is for `"gethostuuid() is disabled."`, which the amalgamation emits on iOS. A
  `clang -fsyntax-only` pass with the `BUILD` defines is a 1-second smoke check.

The recovery policy of the database it opens (`SqliteValueBox`'s self-heal) is in `submodules/Postbox/CLAUDE.md`.
