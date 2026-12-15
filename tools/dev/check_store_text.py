#!/usr/bin/env python3
"""Fail when a store text names a feature as absent, off or concealed (App Review 5.6).

  check_store_text.py [files...]

Without arguments: docs/release/store/review-notes.md, testflight-external.md, listing-en.md, reachable-features.md.
A text that says a feature is "turned off", "hidden", "disabled in this build" or "not available in this build" reads
as a feature that exists and is concealed from the reviewer; say what is reachable, with its path, and nothing else.
Exit 0 when clean, 1 with one line per hit. Pure Python, no network.
"""
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
DEFAULT_FILES = [
    "docs/release/store/review-notes.md",
    "docs/release/store/testflight-external.md",
    "docs/release/store/listing-en.md",
    "docs/release/store/reachable-features.md",
]
# Case-insensitive, whitespace-tolerant.
FORBIDDEN = [
    "turned off",
    "hidden",
    "disabled in this build",
    "not available in this build",
    "removed in this build",
    "switched off",
]
_PATTERNS = [(phrase, re.compile(r"\b" + r"\s+".join(map(re.escape, phrase.split())) + r"\b", re.IGNORECASE))
             for phrase in FORBIDDEN]
# The sentence that states the rule may quote the words; it marks itself with this tag on the same line.
ALLOW_TAG = "5.6-rule-quote"


def check_text(text):
    """[(line number, phrase, line)] for every forbidden phrase in text."""
    hits = []
    for number, line in enumerate(text.splitlines(), 1):
        if ALLOW_TAG in line:
            continue
        for phrase, pattern in _PATTERNS:
            if pattern.search(line):
                hits.append((number, phrase, line.strip()))
    return hits


def main(argv):
    files = argv or [str(ROOT / name) for name in DEFAULT_FILES]
    failed = False
    for name in files:
        for number, phrase, line in check_text(Path(name).read_text(encoding="utf-8")):
            failed = True
            print("%s:%d: \"%s\": %s" % (name, number, phrase, line[:120]))
    if failed:
        print("Store texts must say what is reachable with its path, never what is absent, off or concealed.", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
