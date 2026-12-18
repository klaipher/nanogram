"""Run offline checks on the exact commits being pushed, without modifying the checkout."""
import argparse
import json
import re
import shutil
import subprocess
import tempfile

import reviews
from pathlib import Path

RUFF_RULES = "E9,F,B,ASYNC,PERF,S,PLE,RUF006"
TOOLS = ("ruff", "shellcheck", "actionlint", "zizmor", "gitleaks")


def category(path):
    file = Path(path)
    if file.is_absolute() or ".." in file.parts or any(
            part.lower() in {"signing", "codesigning", "fake-codesigning"} for part in file.parts):
        return None
    if path.startswith(".github/workflows/") and file.suffix in (".yml", ".yaml"):
        return "workflow"
    if file.suffix == ".py":
        return "python"
    if file.suffix in (".sh", ".bash") or path in ("tools/dev/tg", "tools/dev/lint/pre-push"):
        return "shell"
    if file.suffix in (".swift", ".m", ".mm", ".metal", ".c", ".cc", ".cxx", ".cpp", ".h", ".hpp", ".rs", ".go", ".bzl", ".js", ".ts"):
        return "code"
    return None


def hunks(text):
    numbers, added = set(), []
    line = None
    for row in text.splitlines():
        if row.startswith("@@ "):
            header = re.match(r"@@ -\d+(?:,\d+)? \+(\d+)(?:,\d+)? @@", row)
            line = int(header.group(1)) if header else None
        elif line is not None and row.startswith("+"):
            numbers.add(line)
            added.append(row[1:])
            line += 1
        elif line is not None and row.startswith(" "):
            line += 1
    return numbers, added


def unavailable(missing, required):
    return bool(missing and required)


def blocking_python(rule):
    return rule.startswith(("E9", "F63", "F7", "F82", "PLE")) or rule in {
        "invalid-syntax", "S102", "S307", "S506", "S508", "S701", "B012",
    }


def git(*args):
    return subprocess.check_output(["/usr/bin/git", *args])


def base_row(patch, row):
    """Map an unchanged destination row to the source, including deletion-only hunks."""
    offset = 0
    for match in re.finditer(r"^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@", patch, re.M):
        old, removed, new, inserted = map(int, match.groups("1"))
        end = new + max(0, inserted - 1)
        if row <= end:
            break
        offset = old + max(0, removed - 1) - end
    return row + offset


def check_snapshot(directory, paths, changed, added, executables, base, exceptions):
    failures = 0

    def run(tool, *args, stdin=None, cwd=directory):
        command = [executables[tool], *args]
        return subprocess.run(command, cwd=cwd, input=stdin, capture_output=True, text=True, timeout=120)

    def diagnostics(root, name, kind):
        tool = "ruff" if kind == "python" else "shellcheck"
        options = (["check", "--isolated", "--no-cache", "--output-format=json", "--select", RUFF_RULES]
                   if kind == "python" else ["-f", "json", "-S", "warning"])
        result = run(tool, *options, "--", "./" + name, cwd=root)
        if result.returncode not in (0, 1):
            raise SystemExit(f"{tool} could not check {name}")
        for issue in json.loads(result.stdout):
            if kind == "python":
                line = issue["location"]["row"]
                code = issue["code"] or "invalid-syntax"
                blocks = blocking_python(code)
                always = code == "invalid-syntax"
            else:
                line = issue["line"]
                code = "SC" + str(issue["code"])
                blocks = True
                always = issue["level"] == "error"
            yield line, tool + ":" + code, issue["message"], blocks, always

    if added and "gitleaks" in executables:
        result = run("gitleaks", "stdin", "--no-banner", "--redact=100", stdin="\n".join(added))
        if result.returncode:
            print(f"gitleaks: redacted scan failed (exit {result.returncode}). Review added lines locally.")
            failures += 1
    for name, kind in paths.items():
        name_arg = "./" + name
        if kind in ("python", "shell"):
            if ("ruff" if kind == "python" else "shellcheck") not in executables:
                continue
            lines = (Path(directory) / name).read_text().splitlines()
            expired = reviews.expired(exceptions, name, lines)
            touched, patch = changed[name]
            baseline = None
            for line, rule, message, blocks, always in diagnostics(directory, name, kind):
                if reviews.reviewed(exceptions, name, rule, line, lines):
                    continue
                if line not in touched and rule not in expired and not always:
                    # A removed guard or import can break an otherwise unchanged line.
                    if baseline is None:
                        with tempfile.TemporaryDirectory() as old:
                            original = Path(old) / name
                            original.parent.mkdir(parents=True, exist_ok=True)
                            original.write_bytes(git("cat-file", "blob", f"{base}:{name}"))
                            baseline = set(diagnostics(old, name, kind))
                    if (base_row(patch, line), rule, message, blocks, always) in baseline:
                        continue
                print(f"{name}:{line}: {'error' if blocks else 'warning'}: {rule}")
                failures += int(blocks)
        if kind == "workflow":
            if "actionlint" in executables and run("actionlint", "-no-color", name_arg).returncode:
                print(f"{name}: error: actionlint (run actionlint locally for details)")
                failures += 1
            if "zizmor" in executables:
                result = run("zizmor", "--offline", "--no-progress", "--format=json", "--no-exit-codes", name_arg)
                if result.returncode:
                    raise SystemExit(f"zizmor could not check {name}")
                for issue in json.loads(result.stdout):
                    locations = issue.get("locations", [])
                    if len(locations) == 1:
                        point = locations[0].get("concrete", {}).get("location", {}).get("start_point", {})
                        line = point.get("row", -1) + 1
                        if reviews.reviewed(exceptions, name, "zizmor:" + issue["ident"], line,
                                            (Path(directory) / name).read_text().splitlines(), whole_file=True):
                            continue
                    severity = issue["determinations"]["severity"]
                    confidence = issue["determinations"]["confidence"]
                    blocks = severity == "High" and confidence == "High"
                    print(f"{name}: {'error' if blocks else 'warning'}: zizmor {issue['ident']}")
                    failures += int(blocks)
    return failures


def scan_native(files, database):
    """Optional audit with a trusted compile_commands.json from this checkout."""
    if not files or not database.is_file():
        raise SystemExit("--native needs sources and --compile-db pointing to compile_commands.json")
    clang_tidy = shutil.which("clang-tidy") or "/opt/homebrew/opt/llvm/bin/clang-tidy"
    checks = "-*,clang-analyzer-*,bugprone-*,performance-*,objc-*"
    subprocess.run([clang_tidy, "-p", str(database.parent), "--checks=" + checks,
                    "--warnings-as-errors=clang-analyzer-core.*,clang-analyzer-unix.*,clang-analyzer-osx.*",
                    *[str(p.resolve()) for p in files]], check=True)
    subprocess.run([shutil.which("cppcheck") or "/opt/homebrew/bin/cppcheck", "--enable=warning,performance,portability", "--template=gcc",
                    "--project=" + str(database), *["--file-filter=" + str(p.resolve()) for p in files]],
                   check=True)


def apple_analyze():
    """Source sets with known flags, independent of generated Swift modules."""
    sdk = subprocess.check_output(["/usr/bin/xcrun", "--sdk", "iphonesimulator", "--show-sdk-path"], text=True).strip()
    includes = ["submodules/MtProtoKit/PublicHeaders", "submodules/LegacyComponents/PublicHeaders",
                "submodules/LegacyComponents/Sources", "submodules/SSignalKit/SSignalKit/PublicHeaders",
                "submodules/SSignalKit/SSignalKit/Source"]
    sources = ["MtProtoKit/Sources/" + s + ".m" for s in ("MTHttpRequestOperation", "MTSignal", "MTSubscriber")]
    sources.extend(["LegacyComponents/Sources/TGMediaAsset.m", "LegacyComponents/Sources/TGCameraPreviewView.m"])
    for name in sources:
        path = Path("submodules") / name
        print(f"Static Analyzer: {path}", flush=True)
        subprocess.run(["/usr/bin/xcrun", "clang", "--analyze", "-fobjc-arc", "-fmodules", "-target",
                        "arm64-apple-ios26.0-simulator", "-isysroot", sdk, "-Wdeprecated-declarations",
                        "-Xanalyzer", "-analyzer-output=text", *["-I" + p for p in includes], str(path)], check=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--base", default="origin/main")
    parser.add_argument("--tip", default="HEAD")
    parser.add_argument("--require-tools", action="store_true")
    parser.add_argument("--apple-analyze", action="store_true", help="analyze iOS Objective-C media and HTTP files")
    parser.add_argument("--compile-db", type=Path, default=Path("compile_commands.json"))
    parser.add_argument("--native", type=Path, nargs="+", help="run clang-tidy and Cppcheck with a local compilation database")
    parser.add_argument("--index-store", type=Path, help="Periphery audit of an indexed Swift project")
    parser.add_argument("--project-root", type=Path, default=Path.cwd())
    args = parser.parse_args()
    if args.apple_analyze:
        if Path("submodules/telegram-ios/tools/dev/lint").is_dir():
            import os
            os.chdir("submodules/telegram-ios")
        apple_analyze()
    if args.native:
        scan_native(args.native, args.compile_db)
    if args.index_store:
        subprocess.run([shutil.which("periphery") or "/opt/homebrew/bin/periphery", "scan", "--project-root", str(args.project_root.resolve()), "--skip-build",
                        "--index-store-path", str(args.index_store.resolve()), "--retain-public",
                        "--retain-objc-accessible", "--disable-update-check"], check=True)
    if args.apple_analyze or args.native or args.index_store:
        return 0
    base, tip = [git("rev-parse", "--verify", "--end-of-options", ref + "^{commit}").decode().strip()
                 for ref in (args.base, args.tip)]
    executables = {t: shutil.which(t) for t in TOOLS if shutil.which(t)}
    missing = set(TOOLS) - executables.keys()
    if missing:
        print("quality: missing tools: " + ", ".join(sorted(missing)))
        if unavailable(missing, args.require_tools):
            return 2
    options = ["diff", "--no-renames", "--no-ext-diff", "--no-textconv", "--diff-filter=AM", base, tip]
    files = git(*options, "--name-only", "-z").decode().split("\0")
    paths, changed, added = {}, {}, []
    with tempfile.TemporaryDirectory() as tmp:
        for name in files:
            kind = category(name)
            if not kind:
                continue
            patch = git(*options, "-U0", "--no-color", "--", ":(literal)" + name).decode(errors="replace")
            lines, additions = hunks(patch)
            added.extend(additions)
            if kind == "code":
                continue
            path = Path(tmp) / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(git("show", f"{tip}:{name}"))
            paths[name] = kind
            changed[name] = lines, patch
        failures = check_snapshot(tmp, paths, changed, added, executables, base, reviews.committed(git, tip))
    print(f"quality: {len(added)} added source lines, {len(paths)} scripts/workflows, {failures} blocking findings")
    return 1 if failures else 0


if __name__ == "__main__":
    raise SystemExit(main())
