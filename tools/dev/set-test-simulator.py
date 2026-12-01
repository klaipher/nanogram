#!/usr/bin/env python3
"""Point every ios_test_runner at the simulator in build-system/bazel-utils/test_simulator.bzl.

Upstream pins each runner to its CI's device and OS (`device_type = "iPhone 17"`, `os_version = "26.5"`), and
xctestrunner refuses an OS runtime that is not installed, so such a test cannot run here. Run this after every
upstream sync: it replaces a literal `os_version` with TEST_SIMULATOR_OS and a literal device equal to
TEST_SIMULATOR_DEVICE with the constant, and adds the `load` the file then needs. A runner that names another device
on purpose (`"iPhone 18 Pro"`) keeps it. `--check` only reports the files that would change.
"""
import argparse
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
BZL = "build-system/bazel-utils/test_simulator.bzl"
LOAD = 'load("//build-system/bazel-utils:test_simulator.bzl", "TEST_SIMULATOR_DEVICE", "TEST_SIMULATOR_OS")'
OS_LITERAL = re.compile(r'^(\s+os_version = )"[0-9.]+"', re.M)


def default_device(root=ROOT):
    match = re.search(r'^TEST_SIMULATOR_DEVICE = "([^"]+)"', (root / BZL).read_text(), re.M)
    if not match:
        raise SystemExit(f"{BZL} has no TEST_SIMULATOR_DEVICE")
    return match.group(1)


def build_files(root=ROOT):
    out = subprocess.run(["git", "grep", "-l", "-E", '^[[:space:]]+(os_version|device_type) = "', "--", "BUILD", "**/BUILD"],
                         cwd=root, capture_output=True, text=True).stdout
    return [root / line for line in out.splitlines() if line]


def with_load(text):
    """`text` with the test_simulator.bzl load after its last top-level load (or first, without any)."""
    if "test_simulator.bzl" in text:
        return text
    lines = text.split("\n")
    insert_at = 0
    depth = 0
    in_load = False
    for index, line in enumerate(lines):
        if not in_load and line.startswith("load("):
            in_load = True
            depth = 0
        if in_load:
            depth += line.count("(") - line.count(")")
            if depth <= 0:
                in_load = False
                insert_at = index + 1
    lines.insert(insert_at, LOAD)
    return "\n".join(lines)


def rewrite_text(text, device):
    new = OS_LITERAL.sub(lambda m: m.group(1) + "TEST_SIMULATOR_OS", text)
    new = re.sub(r'^(\s+device_type = )"' + re.escape(device) + '"', lambda m: m.group(1) + "TEST_SIMULATOR_DEVICE", new,
                 flags=re.M)
    if new != text:
        new = with_load(new)
    return new


def rewrite(root=ROOT, check=False):
    device = default_device(root)
    drift = []
    for path in build_files(root):
        text = path.read_text()
        new = rewrite_text(text, device)
        if new != text:
            drift.append(path)
            if not check:
                path.write_text(new)
    return drift


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--check", action="store_true", help="only list the files that would change; exit 1 if any")
    args = parser.parse_args(argv)
    drift = rewrite(check=args.check)
    for path in drift:
        print(("drift " if args.check else "updated ") + str(path.relative_to(ROOT)))
    print(f"test simulator: {len(drift)} file(s) {'differ' if args.check else 'rewritten'}")
    return 1 if args.check and drift else 0


if __name__ == "__main__":
    sys.exit(main())
