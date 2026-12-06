
load("@rules_cc//cc:objc_library.bzl", "objc_library")

# The amalgamation comes from the klaipher/sqlcipher-amalgamation submodule (nanogram; SQLCipher 4.21.0 on SQLite 3.54.1):
# sqlite3.c in amalgamation/ and the public headers in amalgamation/headers/sqlcipher/, so `<sqlcipher/sqlite3.h>` keeps
# working. The defines below match Package.swift; keep the two in sync.
public_headers = glob([
    "amalgamation/headers/**/*.h",
])

objc_library(
    name = "sqlcipher",
    enable_modules = True,
    module_name = "sqlcipher",
    srcs = [
        "amalgamation/sqlite3.c",
    ],
    hdrs = public_headers,
    includes = [
        "amalgamation/headers",
    ],
    copts = [
        "-DSQLITE_HAS_CODEC=1",
        "-DSQLCIPHER_CRYPTO_CC=1",
        # Required since SQLCipher 4.6: sqlcipher.c #errors without these.
        "-DSQLITE_EXTRA_INIT=sqlcipher_extra_init",
        # SQLCipher 4.21.0: runs its setup under sqlite3_initialize()'s mutex, so a connection opened on another
        # thread cannot reach the codec first. Needs SQLITE_EXTRA_INIT as well (sqlcipher.c #errors on it alone).
        "-DSQLITE_EXTRA_INIT_MUTEXED=sqlcipher_extra_init",
        "-DSQLITE_EXTRA_SHUTDOWN=sqlcipher_extra_shutdown",
        "-DSQLITE_THREADSAFE=1",
        "-DSQLITE_TEMP_STORE=2",
        "-DSQLITE_ENABLE_FTS5",
        "-DHAVE_USLEEP=1",
        "-DSQLITE_DEFAULT_MEMSTATUS=0",
        "-DSQLITE_OMIT_LOAD_EXTENSION",
        "-DSQLITE_OMIT_DECLTYPE",
        "-DSQLITE_OMIT_PROGRESS_CALLBACK",
        "-DSQLITE_OMIT_DEPRECATED",
        "-DNDEBUG=1",
        "-DSQLITE_MAX_MMAP_SIZE=0",
        # Query planner stability on every connection: a `LIMIT ?` statement is otherwise
        # re-prepared on each call (Postbox clears bindings). Postbox uses no STAT4, LIKE/GLOB or
        # partial indexes, the only planning that reads bound values. Same as
        # SQLITE_DBCONFIG_ENABLE_QPSG, which Swift cannot pass (sqlite3_db_config is variadic).
        "-DSQLITE_ENABLE_QPSG",
        "-Wno-all",
        "-Wno-#warnings",
        # sqlite3.c defines MIN/MAX itself; with modules on, Foundation pulls in
        # <sys/param.h>'s textually different MIN/MAX, and clang warns at every
        # use. The pristine amalgamation is kept unpatched (the 2021 copy had a
        # hand edit normalising these macros); suppress the warning instead.
        "-Wno-ambiguous-macro",
    ],
    sdk_frameworks = [
      "Foundation",
      "Security",
    ],
    visibility = [
        "//visibility:public",
    ],
)
