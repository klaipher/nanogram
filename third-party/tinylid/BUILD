load("@rules_cc//cc:objc_library.bzl", "objc_library")
load("@rules_rust//rust:defs.bzl", "rust_static_library")

# tinylid (https://github.com/dkaraush/tinylid, the submodule in ./tinylid): spoken language identification, used by
# the composer's dictation (submodules/TelegramUI/Components/Chat/ChatInputDictationEngine). See CLAUDE.md.
#
# The flags follow third-party/tinyasr/BUILD, which explains them: pinned -Copt-level=3 (rules_rust would otherwise
# follow the debug compilation mode), NO -Clto (all Rust archives share one std), -Cpanic=abort, and the `std` feature
# so the crate doesn't compile its own allocator and panic runtime. Measured for tinylid too (CLAUDE.md "Build
# flags"): target-cpu, LTO and opt-level 2 change nothing, opt-level s is 4x slower.
#
# The `accelerate` feature (Apple only) runs every matrix multiply (85% of a pass) on Accelerate's cblas_sgemm, i.e.
# the CPU's matrix unit (AMX, SME): a pass ~5x faster (M4). The TinyLID target links Accelerate.framework for it. The
# upstream pin has no such feature, so the flag changes nothing (byte-identical archive) until the pin carries it:
# local branch nanogram/accelerate-gemm (3e258cf) in ./tinylid, which needs a klaipher fork to be published (owner
# decision). CLAUDE.md "Accelerate".
_TINYLID_FLAGS = [
    "-Copt-level=3",
    "-Ccodegen-units=1",
    "-Cpanic=abort",
]

rust_static_library(
    name = "tinylid_archive",
    crate_name = "tinylid",
    crate_root = "tinylid/src/lib.rs",
    srcs = glob(["tinylid/src/**/*.rs"]),
    crate_features = [
        "std",
        "c-api",
        "accelerate",
    ],
    edition = "2024",
    rustc_flags = _TINYLID_FLAGS,
    version = "0.1.0",
)

objc_library(
    name = "TinyLID",
    module_name = "TinyLID",
    enable_modules = True,
    hdrs = ["tinylid/include/tinylid.h"],
    # cblas_sgemm for the `accelerate` feature (a rust_static_library can't carry a framework to the link)
    sdk_frameworks = ["Accelerate"],
    deps = [":tinylid_archive"],
    visibility = ["//visibility:public"],
)

# For the engine's host tests only: no build embeds it; the app downloads the server's copy. Gzipped since dc720ee, as
# the server serves it; the tests unzip it with the engine's own `Gunzip` (`TestResources.tinylidModelURL`).
filegroup(
    name = "model",
    srcs = ["tinylid/tinylid.bin.gz"],
    visibility = ["//visibility:public"],
)
