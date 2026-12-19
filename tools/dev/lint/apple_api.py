"""Summarize Apple compiler diagnostics in existing build logs. No source edits."""
import argparse
import collections
import json
import re
import subprocess
import tempfile
from pathlib import Path
import swift_tool_warnings

ANSI = re.compile(r"\x1b(?:\[[0-9;]*m|\]8;;.*?(?:\x07|\x1b\\))")
DIAGNOSTIC = re.compile(
    r"^(.+?\.(?:swift|m|mm|h|hpp|c|cc|cpp)):(\d+):(\d+): (?:warning|error): (.*)$"
)
DEPRECATED = re.compile(r"\b(?:is|was|has been) (?:deprecated|obsoleted)\b|\[-W(?:error,)?-?deprecated-declarations\]|#DeprecatedDeclaration\b")
ROOT = re.compile(r"(?:^|/)(?=(?:submodules|third-party|packages|Telegram|Telegram-Mac|TelegramShare|NanogramDecoderService|Tests|Watch|WatchKitExtension|nanogram)/)")

def collect(lines):
    result = {}
    for line in lines:
        if "deprecat" not in line and "obsoleted" not in line and "DeprecatedDeclaration" not in line:
            continue
        match = DIAGNOSTIC.match(ANSI.sub("", line))
        if not match:
            continue
        path, lineno, col, message = match.groups()
        if not DEPRECATED.search(message) or any(part in path.split("/") for part in ("bazel-out", "DerivedData", ".build", "GeneratedSources")):
            continue
        root = ROOT.search(path)
        if not root:
            continue
        path = path[root.end():]
        name = re.search(r"['`‘]([^'`’]+)['`’]", message)
        symbol = name.group(1) if name else message.split(" [", 1)[0].strip()
        result.setdefault(path, {}).setdefault(symbol, set()).add((int(lineno), int(col)))
    return result


def additions(previous, current):
    changes = []
    for path, symbols in current.items():
        for symbol, locations in symbols.items():
            added = len(locations) - len(previous.get(path, {}).get(symbol, []))
            if added > 0:
                changes.append((path, symbol, added))
    return sorted(changes)


def verify_tools():
    """Exercise the Apple compilers on generated, deliberately deprecated declarations."""
    checks = [
        ("swiftc", ["-typecheck", "-Werror", "DeprecatedDeclaration"], "probe.swift",
         '@available(*, deprecated, renamed: "current")\nfunc old() {}\nfunc current() {}\nold()\n'),
        ("clang", ["-fsyntax-only", "-Werror=deprecated-declarations"], "probe.m",
         'void old(void) __attribute__((deprecated));\nvoid use(void) { old(); }\n'),
    ]
    with tempfile.TemporaryDirectory() as directory:
        for tool, flags, file, contents in checks:
            path = Path(directory) / file
            path.write_text(contents)
            result = subprocess.run(["/usr/bin/xcrun", tool, *flags, str(path)], capture_output=True, text=True)
            if not result.returncode or not any("error:" in line and "old" in line and DEPRECATED.search(line)
                                               for line in result.stderr.splitlines()):
                raise SystemExit(f"Could not verify {tool} deprecation diagnostics: {result.stderr[:500]}")
            print(f"{tool} deprecation diagnostic OK")
        subprocess.run(["/usr/bin/xcrun", "swift-format", "lint", str(Path(directory) / "probe.swift")], check=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--log", type=Path)
    parser.add_argument("--verify-tools", action="store_true", help="check Swift and Clang warnings and swift-format")
    parser.add_argument("--format-lint", type=Path, nargs="+", help="run Apple's Swift style linter without editing files")
    parser.add_argument("--top", type=int, default=20)
    parser.add_argument("--json", type=Path, help="write locations for review or comparison")
    parser.add_argument("--compare", type=Path, help="previous JSON from an equivalent full build")
    parser.add_argument("--strict", action="store_true", help="fail on additions to --compare or unreviewed Bazel external diagnostics")
    args = parser.parse_args()
    if args.strict and not args.compare:
        parser.error("--strict requires --compare")
    if args.verify_tools:
        verify_tools()
    if args.format_lint:
        subprocess.run(["/usr/bin/xcrun", "swift-format", "lint", "--configuration", json.dumps({"indentation": {"spaces": 4}, "lineLength": 140}), "--", *map(str, args.format_lint)], check=True)
    if not args.log:
        if (args.verify_tools or args.format_lint) and not (args.json or args.strict or args.compare):
            return 0
        parser.error("--log is required for a diagnostic report")
    with args.log.open(errors="replace") as stream:
        external = set()
        rows = collect(record_external(stream, external))
    pending = swift_tool_warnings.report(external)
    counts = collections.Counter()
    for symbols in rows.values():
        for symbol, locations in symbols.items():
            counts[symbol] += len(locations)
    print(f"Apple diagnostics: {sum(counts.values())} locations, {len(rows)} files, {len(counts)} symbols")
    for symbol, count in counts.most_common(args.top):
        print(f"{count:6}  {symbol}")
    differences = []
    if args.compare:
        differences = additions(json.loads(args.compare.read_text()), rows)
        for path, symbol, count in differences:
            print(f"+{count} {path} {symbol}")
    if args.json:
        if args.json.resolve() in [p.resolve() for p in (args.log, args.compare) if p]:
            parser.error("output must differ from inputs")
        args.json.write_text(json.dumps(rows, default=sorted, indent=2, sort_keys=True) + "\n")
    return 1 if args.strict and (differences or pending) else 0


def record_external(lines, diagnostics):
    """Keep the original stream and app baseline intact. Only canonical Bazel paths can match reviews."""
    for line in lines:
        if "external/" in line and ("warning:" in line or "error:" in line):
            plain = ANSI.sub("", line).rstrip("\r\n")
            if re.match(r"^(?:.*?/execroot/[^/]+/)?external/.+?:\d+:\d+: (?:warning|(?:fatal )?error): ", plain):
                diagnostics.add(plain)
        yield line


if __name__ == "__main__":
    raise SystemExit(main())
