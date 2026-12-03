#!/usr/bin/env python3
"""Checks that the `accelerate` feature of tinyasr and tinylid survives a move of their fork pins.

Both crates run their f32 matrix products on Accelerate's cblas_sgemm (the CPU's matrix unit) through the one code
commit our forks (klaipher/tinyasr, klaipher/tinylid, branch nanogram) carry over upstream. Bazel builds them with
rules_rust, which turns BUILD's crate_features into --cfg flags; Cargo.toml is not read. So the feature works only while

  * the pinned commit's src/kernels.rs declares `mod accelerate;` behind #[cfg(... feature = "accelerate" ...)] and
    routes to it (an `accelerate::` path),
  * the pinned commit's src/kernels/accelerate.rs declares cblas_sgemm in an extern block and calls it,
  * third-party/<crate>/BUILD lists "accelerate" in the rust_library's crate_features and "Accelerate" in the objc
    target's sdk_frameworks.

A merge that takes upstream's kernels.rs keeps every build green and silently drops the feature (no error: the flag
then enables nothing). This check catches that without a build. It reads the pin from the superproject commit
(`git ls-tree <rev> <submodule>`), never the submodule's checkout, and the BUILD files from the same commit.

A submodule that is not initialised, or whose object store lacks the pinned commit or file (a shallow clone of another
commit), is skipped with a note, not failed; its BUILD file is still checked. Submodule stores are per worktree (a
linked worktree keeps its own under .git/worktrees/<name>/modules), so the fork side is checked only where the
submodules were initialised. An upstream import (`tg sync-upstream`'s snapshot commit: an `Upstream-Commit` trailer and
one parent, pushed on the `upstream` branch) is upstream's tree, which has neither the fork's kernel nor our BUILD
lines: it is skipped with a note too. The merge that brings it into ours is checked. A revision with neither the BUILD
file nor the pin, whose history never had them (a branch or tag from before 13.5), predates the crate and is skipped;
one whose history had them lost the crate and fails. The pre-push hook (tools/dev/lint/tglint.py) runs it on the tip of
each pushed ref whose push changes third-party/tinyasr/ or third-party/tinylid/. The final proof stays the built
archive: `nm --no-llvm-bc -u libnanogram_rust.a` lists `_cblas_sgemm` (third-party/tinyasr/CLAUDE.md "Accelerate").

Usage (repo root): python3 tools/dev/native/check_accelerate.py [--rev REV ...] [--root PATH] [--quiet]
Exit status: 0 ok (skips included), 1 a check failed, 2 a revision or the repository could not be read.
"""
from __future__ import annotations

import argparse
import ast
import os
import re
import subprocess
import sys
from dataclasses import dataclass
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]


@dataclass(frozen=True)
class Target:
    name: str
    submodule: str  # gitlink path in the superproject
    build: str  # the superproject's BUILD for it
    crate: str  # crate_name of the rust_library
    objc: str  # name of the objc_library that links Accelerate.framework


TARGETS = (
    Target("tinyasr", "third-party/tinyasr/tinyasr", "third-party/tinyasr/BUILD", "tinyasr", "TinyASR"),
    Target("tinylid", "third-party/tinylid/tinylid", "third-party/tinylid/BUILD", "tinylid", "TinyLID"),
)

KERNELS = "src/kernels.rs"
ACCELERATE = "src/kernels/accelerate.rs"
FEATURE = "accelerate"
FRAMEWORK = "Accelerate"
RUST_RULES = ("rust_library", "rust_static_library", "rust_shared_library")
DOCS = 'third-party/tinyasr/CLAUDE.md "Accelerate"'
UPSTREAM_TRAILER = "Upstream-Commit"  # tg sync-upstream's trailer (tools/dev/tg cmd_sync_upstream)


class RevisionError(Exception):
    pass


# --- reading git --------------------------------------------------------------------------------------------------

def git(cwd: Path, *args: str) -> subprocess.CompletedProcess:
    """git in `cwd`, without a hook's GIT_DIR / GIT_INDEX_FILE (they would point every call at the pushing repository)
    and without lazy fetches (a read must never reach the network)."""
    env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
    env["GIT_NO_LAZY_FETCH"] = "1"
    env["GIT_TERMINAL_PROMPT"] = "0"
    return subprocess.run(["git"] + list(args), cwd=cwd, env=env, capture_output=True, text=True, errors="replace")


def tree_entry(repo: Path, rev: str, path: str) -> tuple[str, str] | None:
    """(type, object id) of `path` in `rev`'s tree, or None when the tree has no such path."""
    result = git(repo, "ls-tree", rev, "--", path)
    for line in result.stdout.splitlines():
        meta, _, name = line.partition("\t")
        parts = meta.split()
        if name == path and len(parts) == 3:
            return parts[1], parts[2]
    return None


def has_object(repo: Path, oid: str, kind: str) -> bool:
    return git(repo, "cat-file", "-e", oid + "^{" + kind + "}").returncode == 0


def blob_text(repo: Path, oid: str) -> str:
    return git(repo, "cat-file", "blob", oid).stdout


def submodule_repo(root: Path, path: str) -> Path | None:
    """The submodule's own repository, or None when it is not initialised. An empty submodule directory resolves to the
    superproject in git, which must not be read as the fork."""
    sub = root / path
    if not sub.is_dir():
        return None
    result = git(sub, "rev-parse", "--show-toplevel")
    if result.returncode != 0 or os.path.realpath(result.stdout.strip()) != os.path.realpath(sub):
        return None
    return sub


# --- the fork's sources ---------------------------------------------------------------------------------------------

RAW_STRING = re.compile(r'(?:b|c)?r(#*)"')
CHAR_LITERAL = re.compile(r"'(?:\\(?:x[0-9a-fA-F]{2}|u\{[0-9a-fA-F_]{1,6}\}|.)|[^\\'\n])'")


def rust_code(text: str, strings: bool = True) -> str:
    """The text without comments, read left to right as rustc reads it: line and doc comments, block comments (they
    nest), and string, raw string and char literals, inside which `//` or `/*` is text. Commented-out code does not
    count. With strings=False a literal's contents go too (`"..."` becomes `""`), so a path or a call written inside a
    message does not count as code either. A lifetime (`'a`) is not a char literal."""
    out: list[str] = []
    i, n = 0, len(text)
    while i < n:
        if text.startswith("//", i):
            end = text.find("\n", i)
            i = n if end < 0 else end
            continue
        if text.startswith("/*", i):
            depth, i = 1, i + 2
            while i < n and depth:
                if text.startswith("/*", i):
                    depth, i = depth + 1, i + 2
                elif text.startswith("*/", i):
                    depth, i = depth - 1, i + 2
                else:
                    i += 1
            out.append(" ")
            continue
        raw = RAW_STRING.match(text, i) if i == 0 or not (text[i - 1].isalnum() or text[i - 1] == "_") else None
        if raw:
            close = '"' + raw.group(1)
            end = text.find(close, raw.end())
            end = n if end < 0 else end + len(close)
            out.append(text[i:end] if strings else text[i:raw.end()] + close)
            i = end
            continue
        if text[i] == '"':
            end = i + 1
            while end < n and text[end] != '"':
                end += 2 if text[end] == "\\" else 1
            end = min(end + 1, n)
            out.append(text[i:end] if strings else '""')
            i = end
            continue
        char = CHAR_LITERAL.match(text, i) if text[i] == "'" else None
        if char:
            out.append(char.group(0) if strings else "''")
            i = char.end()
            continue
        out.append(text[i])
        i += 1
    return "".join(out)


MODULE_DECL = re.compile(r"(?P<attrs>(?:#\[[^\]]*\]\s*)*)(?:pub(?:\s*\([^)]*\))?\s+)?mod\s+accelerate\s*;")
CFG_ATTR = re.compile(r"#\[\s*cfg\s*\((?P<pred>[^\]]*)\)\s*\]")
# A cfg predicate's parts: the feature test, a string, the opening of a group (`all(`, `any(`, `not(`), its close.
PRED_TOKEN = re.compile(r'(?P<feature>\bfeature\s*=\s*"accelerate")|"(?:\\.|[^"\\])*"|\b(?P<group>\w+)\s*\(|\)')
ROUTE = re.compile(r"\baccelerate::")
SGEMM_DECL = re.compile(r"\bextern\s*(?:\"C\"\s*)?\{[^}]*\bfn\s+cblas_sgemm\s*\(", re.S)
SGEMM_USE = re.compile(r"\bcblas_sgemm\s*\(")


def feature_tests(pred: str) -> tuple[bool, bool]:
    """(the predicate tests `feature = "accelerate"` outside every not(...), it tests it inside one). A not() around
    another part (`all(feature = "accelerate", not(target_os = "watchos"))`) leaves the gate on."""
    plain = negated = False
    groups: list[str] = []
    for token in PRED_TOKEN.finditer(pred):
        if token.group("feature"):
            if "not" in groups:
                negated = True
            else:
                plain = True
        elif token.group("group"):
            groups.append(token.group("group"))
        elif token.group(0) == ")" and groups:
            groups.pop()
    return plain, negated


def kernels_problems(text: str) -> list[str]:
    code = rust_code(text)
    problems = []
    gated = False
    for match in MODULE_DECL.finditer(code):
        tests = [feature_tests(m.group("pred")) for m in CFG_ATTR.finditer(match.group("attrs"))]
        if any(plain for plain, _ in tests) and not any(negated for _, negated in tests):
            gated = True
    if not gated:
        problems.append(f'{KERNELS} has no `mod accelerate;` behind #[cfg(... feature = "accelerate" ...)]: '
                        f"the feature compiles nothing")
    if not ROUTE.search(rust_code(text, strings=False)):
        problems.append(f"{KERNELS} never routes to the accelerate module (no `accelerate::` path): "
                        f"the feature changes nothing")
    return problems


def accelerate_problems(text: str | None) -> list[str]:
    if text is None:
        return [f"{ACCELERATE} is missing: the accelerate cfg has no cblas_sgemm kernel to compile"]
    problems = []
    if not SGEMM_DECL.search(rust_code(text)):
        problems.append(f"{ACCELERATE} does not declare `fn cblas_sgemm` in an extern block")
    code = rust_code(text, strings=False)
    calls = [m for m in SGEMM_USE.finditer(code) if not re.search(r"\bfn\s+$", code[max(0, m.start() - 16):m.start()])]
    if not calls:
        problems.append(f"{ACCELERATE} never calls cblas_sgemm")
    return problems


# --- the superproject's BUILD ---------------------------------------------------------------------------------------

class Unreadable(Exception):
    pass


def _strings(node: ast.AST, names: dict[str, ast.AST], seen: frozenset = frozenset()) -> list[str]:
    """A list-of-strings expression: list literals, top-level names bound to one, and `+`. Anything else (a select(),
    a function call) is Unreadable: the check reports it instead of guessing."""
    if isinstance(node, (ast.List, ast.Tuple)):
        values = []
        for element in node.elts:
            if not (isinstance(element, ast.Constant) and isinstance(element.value, str)):
                raise Unreadable
            values.append(element.value)
        return values
    if isinstance(node, ast.Name) and node.id in names and node.id not in seen:
        return _strings(names[node.id], names, seen | {node.id})
    if isinstance(node, ast.BinOp) and isinstance(node.op, ast.Add):
        return _strings(node.left, names, seen) + _strings(node.right, names, seen)
    raise Unreadable


def _keyword(call: ast.Call, name: str) -> ast.AST | None:
    return next((k.value for k in call.keywords if k.arg == name), None)


def _constant(call: ast.Call, name: str) -> str | None:
    value = _keyword(call, name)
    return value.value if isinstance(value, ast.Constant) and isinstance(value.value, str) else None


def _list_problem(call: ast.Call, names: dict, attribute: str, wanted: str, label: str, why: str) -> list[str]:
    value = _keyword(call, attribute)
    try:
        values = [] if value is None else _strings(value, names)
    except Unreadable:
        return [f'{label} {attribute} is not a plain list of strings; cannot tell whether "{wanted}" is in it']
    return [] if wanted in values else [f'{label} {attribute} lacks "{wanted}": {why}']


def build_problems(text: str, crate: str, objc: str) -> list[str]:
    try:
        tree = ast.parse(text)
    except SyntaxError as error:
        return [f"cannot be parsed ({error.msg}, line {error.lineno})"]
    names = {}
    for statement in tree.body:
        if isinstance(statement, ast.Assign) and len(statement.targets) == 1 and isinstance(statement.targets[0], ast.Name):
            names[statement.targets[0].id] = statement.value
    calls = [n for n in ast.walk(tree) if isinstance(n, ast.Call) and isinstance(n.func, ast.Name)]
    rust = [c for c in calls if c.func.id in RUST_RULES and
            (_constant(c, "crate_name") or (_constant(c, "name") or "").replace("-", "_")) == crate]
    objcs = [c for c in calls if c.func.id == "objc_library" and _constant(c, "name") == objc]
    problems = []
    if not rust:
        problems.append(f'no rust_library with crate_name = "{crate}"')
    for call in rust:
        problems += _list_problem(call, names, "crate_features", FEATURE, f":{_constant(call, 'name')}",
                                  "the crate builds its NEON kernel and never calls cblas_sgemm")
    if not objcs:
        problems.append(f'no objc_library named "{objc}"')
    for call in objcs:
        problems += _list_problem(call, names, "sdk_frameworks", FRAMEWORK, f":{objc}",
                                  "_cblas_sgemm would be left undefined at the app's link")
    return problems


# --- one target at one revision -------------------------------------------------------------------------------------

def check_target(root: Path, target: Target, rev: str, label: str) -> tuple[list[str], list[str]]:
    problems: list[str] = []
    skips: list[str] = []

    build = tree_entry(root, rev, target.build)
    link = tree_entry(root, rev, target.submodule)
    if build is None and link is None:
        # --full-history: a side branch that had the crate counts, even behind a merge that kept the other side.
        if not git(root, "log", "-1", "--full-history", "--format=%H", rev, "--", target.build, target.submodule).stdout.strip():
            skips.append(f"{target.name}: {label} predates it (no {target.build}, no submodule at {target.submodule}, "
                         f"nor in its history); skipped")
        else:
            problems.append(f"{target.name}: {label} has neither {target.build} nor the submodule at {target.submodule}, "
                            f"which its history had: the crate was removed or moved (update TARGETS in "
                            f"tools/dev/native/check_accelerate.py if it moved)")
        return problems, skips

    if build is None or build[0] != "blob":
        problems.append(f"{target.build} at {label}: missing")
    else:
        problems += [f"{target.build} at {label}: {p}" for p in build_problems(blob_text(root, build[1]),
                                                                               target.crate, target.objc)]

    if link is None or link[0] != "commit":
        problems.append(f"{target.name}: {label} has no submodule at {target.submodule} (update TARGETS in "
                        f"tools/dev/native/check_accelerate.py if it moved)")
        return problems, skips
    pin = link[1]
    where = f"{target.name} at {pin[:10]} ({target.submodule}, pinned by {label})"
    fetch = f"`git submodule update --init --depth 1 {target.submodule}` to check it"

    sub = submodule_repo(root, target.submodule)
    if sub is None:
        skips.append(f"{where}: skipped, the submodule is not initialised (no object store); run {fetch}")
        return problems, skips
    if not has_object(sub, pin, "commit"):
        skips.append(f"{where}: skipped, the pinned commit is not in the submodule's object store; run {fetch}")
        return problems, skips

    texts: dict[str, str | None] = {}
    for path in (KERNELS, ACCELERATE):
        entry = tree_entry(sub, pin, path)
        if entry is None or entry[0] != "blob":
            texts[path] = None
        elif not has_object(sub, entry[1], "blob"):
            skips.append(f"{where}: skipped, {path} is not in the submodule's object store (a partial clone); run {fetch}")
            return problems, skips
        else:
            texts[path] = blob_text(sub, entry[1])

    kernels = texts[KERNELS]
    if kernels is None:
        problems.append(f"{where}: {KERNELS} is missing (the fork's layout changed; update this check with it)")
    else:
        problems += [f"{where}: {p}" for p in kernels_problems(kernels)]
    problems += [f"{where}: {p}" for p in accelerate_problems(texts[ACCELERATE])]
    return problems, skips


def resolve(root: Path, rev: str) -> str:
    result = git(root, "rev-parse", "--verify", "--quiet", rev + "^{commit}")
    if result.returncode != 0:
        raise RevisionError(f"{rev} is not a commit in {root}")
    return result.stdout.strip()


def is_upstream_import(root: Path, commit: str) -> bool:
    """tg sync-upstream's snapshot: an Upstream-Commit trailer in the message's trailer block (a line elsewhere does not
    count) on a commit with at most one parent (the merge that brings an import into ours is never one)."""
    out = git(root, "log", "-1", f"--format=%P%x00%(trailers:key={UPSTREAM_TRAILER},valueonly)", commit).stdout
    parents, _, value = out.partition("\0")
    return len(parents.split()) <= 1 and bool(value.strip())


def check(root: Path, revs: list[str], targets: tuple[Target, ...] = TARGETS) -> tuple[list[str], list[str]]:
    """(problems, skips) over every target at every revision. Raises RevisionError for a revision git cannot read."""
    root = Path(root)
    problems: list[str] = []
    skips: list[str] = []
    for rev in revs:
        commit = resolve(root, rev)
        label = rev if rev == "HEAD" else commit[:10]
        if is_upstream_import(root, commit):
            skips.append(f"{label} is an upstream import (Upstream-Commit trailer): upstream's tree has no Accelerate; "
                         f"skipped, the merge into ours is checked")
            continue
        for target in targets:
            p, s = check_target(root, target, commit, label)
            problems += p
            skips += s
    return problems, skips


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--root", default=str(ROOT), help="the iOS repository (default: this checkout)")
    parser.add_argument("--rev", action="append", help="superproject commit to read the pins and BUILD files from "
                        "(repeatable; default HEAD)")
    parser.add_argument("--quiet", action="store_true", help="print only skips and problems")
    args = parser.parse_args(argv)
    root = Path(args.root)
    revs = list(dict.fromkeys(args.rev or ["HEAD"]))
    try:
        problems, skips = check(root, revs)
    except RevisionError as error:
        print(f"check_accelerate: {error}", file=sys.stderr)
        return 2
    for skip in skips:
        print(f"check_accelerate: {skip}", flush=True)
    for problem in problems:
        print(f"check_accelerate: {problem}", file=sys.stderr)
    if problems:
        print(f"check_accelerate: {len(problems)} problem(s): the accelerate feature (cblas_sgemm on the matrix unit) "
              f"would drop out without a build error. Restore the fork's Accelerate commit or the BUILD lines; see {DOCS}.",
              file=sys.stderr)
        return 1
    if not args.quiet:
        print(f"check_accelerate: ok ({len(revs)} commit(s), {len(TARGETS)} crates each, {len(skips)} skip(s))")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
