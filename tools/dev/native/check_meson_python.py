#!/usr/bin/env python3
"""Static check of the pinned Meson interpreter (`tg doctor`, pure Python, no network).

Meson runs on `@meson_python` (build-system/python/meson_python.bzl), a python-build-standalone CPython pinned by sha256,
never on the system Python (3.9 on Xcode and on the tart VMs). This checks that the pins are complete and that the
interpreter is new enough for the pinned Meson. Exit 0 when fine, 1 with the reasons otherwise.
"""
from __future__ import annotations

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]

# Minimum Python of a Meson minor release (https://mesonbuild.com/Release-notes.html); extend when bumping Meson.
MESON_MIN_PYTHON = {(1, 6): (3, 7), (1, 11): (3, 7), (1, 12): (3, 10)}


def _tuple(text: str) -> tuple[int, ...]:
    return tuple(int(part) for part in text.split("."))


def check(root: Path = ROOT) -> list[str]:
    problems: list[str] = []
    bzl = (root / "build-system/python/meson_python.bzl").read_text()
    module = (root / "MODULE.bazel").read_text()
    python = re.search(r'^PYTHON = "([\d.]+)"', bzl, re.M)
    tag = re.search(r'^TAG = "(\d+)"', bzl, re.M)
    if not python or not tag:
        return ["meson_python.bzl: PYTHON or TAG missing"]
    hashes = re.findall(r'\("[\w-]+", "([0-9a-f]+)"\)', bzl)
    if len(hashes) != 4 or any(len(h) != 64 for h in hashes):
        problems.append("meson_python.bzl: expected four 64-hex sha256 values, found %r" % hashes)
    meson = re.search(r'name = "meson",\s*sha256 = "([0-9a-f]{64})",\s*strip_prefix = "meson-([\d.]+)",\s*urls = \["[^"]*/download/([\d.]+)/meson-([\d.]+)\.tar\.gz"\]', module)
    if not meson:
        return problems + ["MODULE.bazel: the @meson http_archive is not in the expected form"]
    version = meson.group(2)
    if len({version, meson.group(3), meson.group(4)}) != 1:
        problems.append("MODULE.bazel: @meson strip_prefix and url versions differ")
    if "meson_python(name = \"meson_python\")" not in module:
        problems.append("MODULE.bazel: @meson_python is not instantiated")
    major_minor = _tuple(version)[:2]
    need = MESON_MIN_PYTHON.get(major_minor)
    if need is None:
        problems.append("Meson %s: add its minimum Python to MESON_MIN_PYTHON in check_meson_python.py" % version)
    elif _tuple(python.group(1))[:2] < need:
        problems.append("Meson %s needs Python >= %s, the pinned interpreter is %s" % (version, ".".join(map(str, need)), python.group(1)))
    dav1d = (root / "third-party/dav1d/BUILD").read_text()
    for needle in ("@meson_python//:bin/python3", "MESON_PYTHON"):
        if needle not in dav1d:
            problems.append("third-party/dav1d/BUILD does not use %s" % needle)
    return problems


def main() -> int:
    problems = check()
    for problem in problems:
        print("meson-python: " + problem, file=sys.stderr)
    if not problems:
        print("meson-python: ok")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
