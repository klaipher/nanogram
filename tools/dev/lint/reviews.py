"""Point exceptions for reviewed diagnostics. Moving or editing a site reopens it."""
import hashlib
import json
from pathlib import Path


def fingerprint(lines, line, *, whole_file=False):
    if line < 1 or line > len(lines):
        raise ValueError("review line outside source")
    scope = lines if whole_file else lines[max(0, line - 6):line + 5]
    return hashlib.sha256("\n".join(scope).encode()).hexdigest()


def read(path):
    return parse(Path(path).read_text())


def committed(git, tip):
    """Read only data from the pushed tree. Older trees can predate the registry."""
    path = "tools/dev/lint/reviewed.json"
    if not git("ls-tree", "--name-only", tip, "--", path):
        return []
    return parse(git("cat-file", "blob", f"{tip}:{path}"))


def parse(raw):
    entries = json.loads(raw)
    for item in entries:
        if not item["reason"].strip() or not item["rule"] or not item["path"] or item["line"] < 1:
            raise ValueError("Each lint review needs a rule, source location and reason")
    return entries


def reviewed(entries, path, rule, line, lines, *, whole_file=False):
    for item in entries:
        if (item["path"], item["rule"], item["line"]) == (path, rule, line):
            return 1 <= line <= len(lines) and item["sha256"] == fingerprint(lines, line, whole_file=whole_file)
    return False


def expired(entries, path, lines):
    """Recheck this rule on this file when a reviewed site changed or moved."""
    return {item["rule"] for item in entries if item["path"] == path
            and not reviewed(entries, path, item["rule"], item["line"], lines)}
