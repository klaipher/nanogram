"""Hermetic CPython for Meson (`@meson_python`).

Meson 1.12 needs Python >= 3.10, the system Python of Xcode and of the tart CI VMs is 3.9, and `tg setup` must not
depend on uv or Homebrew. The interpreter is therefore a python-build-standalone (astral-sh) `install_only_stripped`
archive for the host, pinned by sha256 and fetched by Bazel into the repository cache. Only the host's archive is
downloaded. Bump: pick a release tag, copy the four sha256 values from its SHA256SUMS, update PYTHON and TAG together.
"""

PYTHON = "3.13.18"
TAG = "20261215"

# (os, arch) of the Bazel host -> (python-build-standalone target triple, sha256 of the install_only_stripped archive)
_ARCHIVES = {
    ("mac os x", "aarch64"): ("aarch64-apple-darwin", "d48c41b0e03bb060c3a87e18b00e4b1947671fb0286fa6c9066e1637f40c82c8"),
    ("mac os x", "x86_64"): ("x86_64-apple-darwin", "f42a1c210e73a27dcbecb5bafc0ef6733b5d9f2606c73fc714ecef3e3428cfc0"),
    ("linux", "aarch64"): ("aarch64-unknown-linux-gnu", "6ba18019c976442543df14609e3c8d32943a85dff417900cea3fc9290a61748d"),
    ("linux", "x86_64"): ("x86_64-unknown-linux-gnu", "ff74eb4cbfedf13968cb04545b4626bbcd1c05bf976f7dbaa625cb5143ef44b7"),
}

_BUILD = """
package(default_visibility = ["//visibility:public"])
exports_files(["bin/python3"])
filegroup(
    name = "all",
    srcs = glob(
        ["**"],
        exclude = [
            "lib/python3*/test/**",
            "lib/python3*/idlelib/**",
            "lib/python3*/turtledemo/**",
            "lib/python3*/**/__pycache__/**",
            "share/**",
        ],
    ),
)
"""

def _impl(rctx):
    os_name = rctx.os.name.lower()
    if os_name.startswith("mac"):
        os_name = "mac os x"
    arch = rctx.os.arch
    if arch == "arm64":
        arch = "aarch64"
    elif arch == "amd64":
        arch = "x86_64"
    entry = _ARCHIVES.get((os_name, arch))
    if not entry:
        fail("meson_python: no pinned CPython for host %s/%s" % (rctx.os.name, rctx.os.arch))
    triple, sha256 = entry
    rctx.download_and_extract(
        url = "https://github.com/astral-sh/python-build-standalone/releases/download/%s/cpython-%s%%2B%s-%s-install_only_stripped.tar.gz" % (TAG, PYTHON, TAG, triple),
        sha256 = sha256,
        stripPrefix = "python",
    )
    rctx.file("BUILD.bazel", _BUILD)

meson_python = repository_rule(
    implementation = _impl,
    doc = "A pinned standalone CPython (>= 3.10) that runs Meson.",
)
