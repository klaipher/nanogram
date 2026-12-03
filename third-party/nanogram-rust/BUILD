load("@rules_rust//rust:defs.bzl", "rust_static_library")

# ONE Rust archive for the whole app: the MTProto engine, wallet-engine, tlottie, tinyasr and tinylid. Each is a
# rust_library in its own package; their objc_library wrappers (MTProtoEngineFFI, wallet_engine, TLottieBinding,
# TinyASR, TinyLID) all depend on this archive. The Mac's nanogram-rust (Cargo.toml and src/lib.rs next to this file) links the
# first three the same way; ios.rs is this target's crate root.
#
# Why one archive: Make.py's release_arm64 passes `--@rules_rust//rust/settings:lto=fat`, and rules_rust 0.75 adds
# -Clto=fat to EVERY rust_static_library (rust/private/lto.bzl, construct_lto_arguments). Each separately LTO-ed
# archive then carries its own internalized copy of std plus global `_rust_eh_personality` and
# `std::panicking::EMPTY_PANIC` (ld warns "duplicate symbol"). Measured on cargo-built aarch64-apple-ios archives with
# these flags (rustc 1.99.1, -Ctarget-cpu=apple-a12, a dead-stripped test link that takes the address of every exported
# C symbol, 2026-12-02; corrected by review 2026-12-03). In the App Store link mode:
#   five separate fat-LTO archives (cargo-built, the release layout before): __text 4,410,836 B
#   all five in one fat-LTO archive (this target):                          __text 3,574,612 B (-836 KB)
# About 44 KB of that is cargo building the crates the engine and wallet-engine share (aes, sha2, zeroize) once, which
# Bazel's two crate hubs do not; the integration's measurement gives -792 KB (4,298,328 -> 3,506,668 B), and the Bazel
# release before this target was about 4,473,264 B. The first test link (`clang -O2` with ld's identical-code folding,
# not the App Store mode) gave smaller figures:
#   five separate fat-LTO archives:                                         __text 4,293,132 B
#   the same five without LTO (debug and simulator builds):                 __text 3,684,528 B
#   engine + wallet + tlottie in one, tinyasr and tinylid separate, fat:    __text 3,904,016 B
#   all five in one fat-LTO archive:                                        __text 3,543,252 B (-750 KB)
# The libraries' own code is the same: 599 of 609 common engine functions keep their exact size, and the AES-IGE,
# AES-CTR and session hot paths are byte-for-byte the same size. Shared std generics get more callers, so inlining moves
# in a few cold paths (tlottie's mask collection, tinyasr's text normalisation; each crate's total within 1%).
# tlottie rendering 8 of the app's animations (7,940 frames at 512 px, 6 alternating runs, aarch64-apple-darwin with
# the same flags): 22,400 M instructions from this archive against 22,432 M from its own (median, -0.1%).
# An executable (the app, an extension) that references only one library's symbols still dead-strips the rest
# (tlottie alone, measured with the earlier engine + wallet + tlottie archive: 627.5 KB of __text from its own fat
# archive, 629.9 KB from the combined one), so it pays nothing extra; so does a framework linked with an
# exported-symbols list (release TelegramCore, TelegramUI, WidgetRuntime in Telegram/BUILD). A dylib, framework or test
# bundle linked without one exports every global of the one object, so it keeps the whole object and needs every
# library that object references (libz for the engine, Accelerate for tinyasr and tinylid).
# third-party/mtproto-engine/scripts/verify-ios-link.sh <unstripped binary> fails when std is duplicated.
#
# Without LTO (every configuration except release_arm64) the archive bundles the crates' rlibs and one std, exactly as
# the separate archives did: ld64 pulls only the members it needs.
#
# The `extern crate` lines in ios.rs are what links the crates: rustc drops an unused --extern dependency, and only
# linked crates keep their #[no_mangle] exports in the staticlib. The exported C symbols (mt_*, tlottie_*, tinyasr_*,
# tinylid_*, uniffi_wallet_engine_*, ffi_wallet_engine_*, UNIFFI_META_*) are the union of the five separate archives'
# (568, compared with nm on cargo-built iOS archives), and no symbol is defined twice.
#
# Frameworks: a rust_static_library cannot carry sdk_frameworks; the objc_library wrappers do (wallet_engine:
# Foundation, Security). A crate feature that needs a framework (tinyasr/tinylid `accelerate`) puts it on its wrapper; in an LTO
# build every binary that links one wrapper loads the whole object. In an executable, or a framework linked with an
# exported-symbols list, ld's -dead_strip drops the unreferenced code before it checks undefined symbols; a dylib,
# framework or test bundle without an exported-symbols list keeps it, so watch those links for undefined
# `_inflate`/`_deflate` (libz) and `_cblas_sgemm` (Accelerate).
#
# -Copt-level=3 pinned: in release this crate's opt-level drives the fat-LTO pipeline. -Cpanic=abort as everywhere.
rust_static_library(
    name = "nanogram_rust_archive",
    crate_name = "nanogram_rust",
    crate_root = "ios.rs",
    srcs = ["ios.rs"],
    edition = "2021",
    rustc_flags = [
        "-Copt-level=3",
        "-Ccodegen-units=1",
        "-Cpanic=abort",
    ],
    version = "0.1.0",
    deps = [
        "//submodules/tlottie:tlottie_crate",
        "//third-party/mtproto-engine:mtproto_engine_ffi",
        "//third-party/tinyasr:tinyasr_crate",
        "//third-party/tinylid:tinylid_crate",
        "//third-party/wallet-engine:wallet_engine_crate",
    ],
    visibility = [
        "//submodules/tlottie:__pkg__",
        "//third-party/mtproto-engine:__pkg__",
        "//third-party/tinyasr:__pkg__",
        "//third-party/tinylid:__pkg__",
        "//third-party/wallet-engine:__pkg__",
    ],
)
