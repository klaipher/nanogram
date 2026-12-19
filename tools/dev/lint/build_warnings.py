"""Stream build output unmodified. Reject new compiler diagnostics before a successful build can ship."""
import json
from pathlib import Path
import re
import sys

import apple_api
import reviews
import swift_tool_warnings

ROOT = Path(__file__).resolve().parents[3]
DIAGNOSTIC = re.compile(
    r"^(?:libpng |[^\s|].*?:\d+(?::\d+)?: |(?:ld(?:64)?|swift(?:c|-frontend)?|clang(?:\+\+)?|"
    r"metal|libtool|xcodebuild|<unknown>|<module-includes>): )?(?:warning|(?:fatal )?error): "
)

# These two diagnostics are technical debt. The old call remains necessary until an
# equivalent address model or a tested background-launch architecture exists.
COMPATIBILITY = {
    "submodules/Geocoding/Sources/Geocoding.swift:10:17: warning: 'placemark' was deprecated in iOS 26.0: "
    "Use location, address and addressRepresentations instead [#DeprecatedDeclaration]":
        "ebb061283ea085b1b90bb5ad66f62439e6c4d24544779cdcfb4aa91e8bfa6478",
    "submodules/Display/Source/NativeWindowHostView.swift:320:15: warning: 'init(frame:)' was deprecated in iOS 26.0: "
    "Use init(windowScene:) instead. [#DeprecatedDeclaration]":
        "877ef16ce4dad33cea107680d412a8aa487d1120d87996ac88714016158edfb0",
}


def compatibility(line, root=ROOT):
    digest = COMPATIBILITY.get(line)
    if digest is None:
        return False
    path, number, _ = line.split(":", 2)
    try:
        lines = (root / path).read_text().splitlines()
        return reviews.fingerprint(lines, int(number)) == digest
    except (OSError, ValueError):
        return False


def check(stream, out, report):
    diagnostics = set()
    for raw in stream:
        out.write(raw)
        out.flush()
        if "warning" in raw or "error" in raw:
            line = apple_api.ANSI.sub("", raw).rstrip("\r\n")
            if DIAGNOSTIC.match(line):
                diagnostics.add(line)
    try:
        lock = json.loads((ROOT / "MODULE.bazel.lock").read_text())
        hosts = swift_tool_warnings.reviewed(lock["registryFileHashes"])
    except (OSError, ValueError, KeyError, TypeError, AttributeError):
        hosts = {}
    reviewed = diagnostics.intersection(hosts)
    known = {line for line in diagnostics if compatibility(line)}
    pending = diagnostics - reviewed - known
    print(f"Compiler diagnostics: {len(pending)} unreviewed, {len(known)} compatibility, "
          f"{len(reviewed)} host tools. Target: 0.", file=report)
    return int(bool(pending))


if __name__ == "__main__":
    sys.exit(check(sys.stdin, sys.stdout, sys.stderr))
