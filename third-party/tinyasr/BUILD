load("@rules_cc//cc:objc_library.bzl", "objc_library")
load("@rules_rust//rust:defs.bzl", "rust_library")

# tinyasr (https://github.com/dkaraush/tinyasr; the submodule in ./tinyasr is our fork klaipher/tinyasr, branch nanogram,
# upstream's 5144cc9, library version 7, plus the `accelerate` feature and the macOS 13.5.0 patch set as commits; pin 99160e98): on-device streaming speech
# recognition, used by the composer's dictation (submodules/TelegramUI/Components/Chat/ChatInputDictationEngine).
# See CLAUDE.md.
#
# Pinned, not inherited. rules_rust follows Bazel's compilation mode, so under --configuration=debug_* the recognizer
# would otherwise compile at -Copt-level=0 and fall far behind real time. 3 is the fastest level measured (CLAUDE.md
# "Build flags", 2026-12-02): 2 is 8-12% slower, s 2.5x slower for 100 KB less code.
#
# No -Clto in these flags (the crate's own Cargo profile asks for thin LTO, which is for cargo builds). This crate is a
# rust_library; the only LTO is the release build's rules_rust `lto=fat` over the ONE app-wide archive that holds it,
# //third-party/nanogram-rust:nanogram_rust_archive, with the other Rust libraries and a single std. Separate
# fat-LTO archives each internalize their own std (an iOS link of tinyasr's beside tinylid's failed on duplicate
# `_rust_eh_personality` and `std::panicking::EMPTY_PANIC`, probe 2026-12-02); third-party/nanogram-rust/BUILD has
# the measurements. rules_rust also passes -Cembed-bitcode=no, which rustc refuses beside -Clto.
#
# No -Ctarget-cpu beyond .bazelrc's apple-a12: apple-a13 (dotprod enabled statically) measured within noise, since the
# integer kernels are picked at runtime and written as inline asm; and A12 iPads still run iOS 26.
#
# -Cpanic=abort: a panic cannot unwind across `extern "C"` anyway. Consequence to know: a tinyasr bug is an app crash.
#
# The `std` feature is required, not only for speed: without it the crate compiles its own `#[global_allocator]`,
# `#[panic_handler]` and `rust_eh_personality`, which would collide with tinylid's and the other archives'. With `std`
# it also detects `i8mm` and `dotprod` at runtime, so no target-feature flag is needed and older chips take the plain
# NEON kernel.
#
# The `accelerate` feature (Apple only) runs the f32 products (attention, f32 weights, Silero VAD) on Accelerate's
# cblas_sgemm, i.e. the CPU's matrix unit (AMX, SME): 17% off a file pass, 8% off a stream (M4). The TinyASR target
# links Accelerate.framework for it. The feature is our fork's one commit (901eb45 on upstream's 58acbfd); upstream's
# crate has no such feature, where the flag would change nothing (byte-identical archive). CLAUDE.md "Accelerate".
_TINYASR_FLAGS = [
    "-Copt-level=3",
    "-Ccodegen-units=1",
    "-Cpanic=abort",
]

# The crate the app links: tinyasr's C API (`tinyasr/include/tinyasr.h`). It reaches the app through ONE app-wide Rust
# archive, //third-party/nanogram-rust:nanogram_rust_archive (with the MTProto engine, wallet-engine, tlottie and
# tinylid): release builds' rules_rust `lto=fat` LTO-s every rust_static_library, so separate archives would each
# carry their own std (measurements in that BUILD).
rust_library(
    name = "tinyasr_crate",
    crate_name = "tinyasr",
    crate_root = "tinyasr/src/lib.rs",
    srcs = glob(["tinyasr/src/**/*.rs"]),
    crate_features = [
        "std",
        "c-api",
        "accelerate",
    ],
    edition = "2024",
    rustc_flags = _TINYASR_FLAGS,
    version = "0.1.0",
    visibility = ["//third-party/nanogram-rust:__pkg__"],
)

objc_library(
    name = "TinyASR",
    module_name = "TinyASR",
    enable_modules = True,
    hdrs = [
        "tinyasr/include/tinyasr.h",
    ],
    # cblas_sgemm for the `accelerate` feature. The crate reaches the link through
    # //third-party/nanogram-rust:nanogram_rust_archive, and a rust_static_library can't carry a framework (see there).
    sdk_frameworks = ["Accelerate"],
    deps = ["//third-party/nanogram-rust:nanogram_rust_archive"],
    visibility = ["//visibility:public"],
)

# The recognizer packs and the voice activity model every pack needs, gzipped: the same files the server lists
# (messages.getTranscriptionModels). For the engine's host tests only: no build embeds them; the app downloads them.
filegroup(
    name = "models",
    srcs = [
        "tinyasr/models/ar.tzf.gz",
        "tinyasr/models/en-es-it-pt.tzf.gz",
        "tinyasr/models/en-fa.tzf.gz",
        "tinyasr/models/en-km.tzf.gz",
        "tinyasr/models/en-ru-uk.tzf.gz",
        "tinyasr/models/fr-de.tzf.gz",
        "tinyasr/models/id-ms.tzf.gz",
        "tinyasr/models/silero_vad.onnx.gz",
        "tinyasr/models/tinylid.bin.gz",
        "tinyasr/models/uz.tzf.gz",
    ],
    visibility = ["//visibility:public"],
)
