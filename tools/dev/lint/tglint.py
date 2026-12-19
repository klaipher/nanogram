#!/usr/bin/env python3
"""Lint and test guardrails for changed code.

  tglint.py install                 download the pinned SwiftLint (checksum verified)
  tglint.py lint [--base REV]       lint changed Swift lines (default: working tree vs HEAD)
  tglint.py lint --commits A..B     lint the lines B changes relative to A, as committed in B
  tglint.py affected-tests [paths]  test targets for changed paths (default: working tree vs HEAD)
  tglint.py pre-push REMOTE URL     git pre-push hook (reads refs on stdin)
  tglint.py install-hook [--uninstall]

See docs/guardrails.md.
"""

import argparse
import hashlib
import json
import ast
import os
import re
import shutil
import subprocess
import sys
import tempfile
import urllib.request
import zipfile

import changelog_reminder
import reviews

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), '..', '..', '..'))
LINT_DIR = os.path.join(ROOT, 'tools', 'dev', 'lint')
CONFIG = os.path.join(LINT_DIR, 'swiftlint.yml')

SWIFTLINT_VERSION = '0.65.1'
SWIFTLINT_URL = 'https://github.com/realm/SwiftLint/releases/download/{v}/portable_swiftlint.zip'.format(v=SWIFTLINT_VERSION)
# GitHub's asset digest for portable_swiftlint.zip (macOS universal binary).
SWIFTLINT_SHA256 = 'c1e429b0599cf1b516f369a2d9ec04eaf0e436f3c12b637df8851fa52ff694d0'

ZERO_SHA = '0' * 40

# Not ours to lint: vendored code and build outputs.
EXCLUDED_PREFIXES = (
    'third-party/',
    'build-input/',
    'bazel-',
)

WIDE_TYPES = r'(?:Int|Int64|UInt64|Double|Float|Float64|CGFloat|TimeInterval|CFAbsoluteTime|CFTimeInterval|Date)'

TEST_RULE_KINDS = ('ios_unit_test', 'sharded_ios_unit_test', 'swift_test', 'strict_swift_test', 'cc_test', 'objc_test', 'macos_unit_test')

# Fallback to dependents' tests is capped so a core module does not run half the suite.
MAX_DEPENDENT_TESTS = 3


def tools_dir():
    return os.environ.get('TG_TOOLS_DIR', os.path.join(os.path.expanduser('~'), '.cache', 'telegram-ios', 'tools'))


def swiftlint_path():
    return os.path.join(tools_dir(), 'swiftlint-' + SWIFTLINT_VERSION, 'swiftlint')


def git(*args, cwd=None, check=True, input=None):
    result = subprocess.run(['git'] + list(args), cwd=cwd or ROOT, input=input, capture_output=True, text=True,
                            encoding='utf-8', errors='replace')
    if check and result.returncode != 0:
        raise RuntimeError('git {} failed: {}'.format(' '.join(args), result.stderr.strip()))
    return result.stdout


# --- SwiftLint install -------------------------------------------------------

def sha256_of(path):
    digest = hashlib.sha256()
    with open(path, 'rb') as f:
        for chunk in iter(lambda: f.read(1 << 20), b''):
            digest.update(chunk)
    return digest.hexdigest()


def cmd_install(_args):
    target = swiftlint_path()
    if os.path.exists(target):
        print('SwiftLint {} already installed: {}'.format(SWIFTLINT_VERSION, target))
        return 0
    directory = os.path.dirname(target)
    os.makedirs(os.path.dirname(directory), exist_ok=True)
    work = tempfile.mkdtemp(prefix='swiftlint-', dir=os.path.dirname(directory))
    try:
        archive = os.path.join(work, 'portable_swiftlint.zip')
        print('Downloading ' + SWIFTLINT_URL)
        with urllib.request.urlopen(SWIFTLINT_URL) as response, open(archive, 'wb') as out:
            shutil.copyfileobj(response, out)
        actual = sha256_of(archive)
        if actual != SWIFTLINT_SHA256:
            print('error: checksum mismatch for portable_swiftlint.zip: got {}, want {}'.format(actual, SWIFTLINT_SHA256), file=sys.stderr)
            return 1
        unpacked = os.path.join(work, 'unpacked')
        with zipfile.ZipFile(archive) as z:
            member = z.getinfo('swiftlint')
            z.extract(member, unpacked)
        binary = os.path.join(unpacked, 'swiftlint')
        os.chmod(binary, 0o755)
        os.makedirs(directory, exist_ok=True)
        os.replace(binary, target)
    finally:
        shutil.rmtree(work, ignore_errors=True)
    print('Installed SwiftLint {} to {}'.format(SWIFTLINT_VERSION, target))
    return 0


# --- Changed lines -------------------------------------------------------------

HUNK_RE = re.compile(r'^@@ -\d+(?:,\d+)? \+(\d+)(?:,(\d+))? @@')


def parse_unified_diff(text):
    """Maps each new-side path in a `git diff -U0` to the set of added/changed line numbers."""
    changed = {}
    path = None
    for line in text.splitlines():
        if line.startswith('+++ '):
            target = line[4:].rstrip('\t')
            if target == '/dev/null':
                path = None
            else:
                path = target[2:] if target.startswith('b/') else target
                changed.setdefault(path, set())
            continue
        match = HUNK_RE.match(line)
        if match and path is not None:
            start = int(match.group(1))
            count = 1 if match.group(2) is None else int(match.group(2))
            changed[path].update(range(start, start + count))
    return {p: lines for p, lines in changed.items()}


def is_lintable(path):
    return (path.endswith('.swift') and not path.startswith(EXCLUDED_PREFIXES)
            and not os.path.isabs(path) and '..' not in path.split('/'))


def changed_lines_worktree(base):
    diff = git('-c', 'core.quotePath=false', 'diff', '-U0', '--no-color', '--no-ext-diff', '--no-textconv', '--diff-filter=AMR', '-M', base, '--', '*.swift')
    changed = parse_unified_diff(diff)
    for path in git('ls-files', '--others', '--exclude-standard', '-z', '--', '*.swift').split('\0'):
        if not is_lintable(path):
            continue
        full = os.path.join(ROOT, path)
        if os.path.islink(full):
            continue
        with open(full, encoding='utf-8', errors='replace') as f:
            count = sum(1 for _ in f)
        changed[path] = set(range(1, count + 1))
    return {p: l for p, l in changed.items() if is_lintable(p)}


def changed_lines_commits(base, head):
    diff = git('-c', 'core.quotePath=false', 'diff', '-U0', '--no-color', '--no-ext-diff', '--no-textconv', '--diff-filter=AMR', '-M', base, head, '--', '*.swift')
    return {p: l for p, l in parse_unified_diff(diff).items() if is_lintable(p)}


def upstream_imports(base, head):
    """Upstream release imports (`tg sync-upstream` commits, trailer Upstream-Commit) that the range brings in."""
    return git('rev-list', '--grep', '^Upstream-Commit: ', '{}..{}'.format(base, head), check=False).split()


UPSTREAM_PATCHES = os.path.join(LINT_DIR, 'upstream-patches.txt')


def upstream_patch_commits(path=UPSTREAM_PATCHES):
    """Commits that apply Telegram's own code outside `tg sync-upstream` (the core patch Telegram for macOS ships for
    its telegram-ios pin), one full or abbreviated sha per line, `#` comments. Their lines are upstream's code."""
    if not os.path.exists(path):
        return []
    commits = []
    with open(path, encoding='utf-8') as f:
        for line in f:
            word = line.split('#', 1)[0].strip()
            if word:
                commits.append(word)
    return commits


def lines_blamed_on(commits, head, changed):
    """path -> the lines of `changed` that `git blame head` attributes to one of `commits` (still as they applied them)."""
    if not commits:
        return {}
    full = set()
    for c in commits:
        sha = git('rev-parse', '--verify', '--quiet', c + '^{commit}', check=False).strip()
        if sha:
            full.add(sha)
    if not full:
        return {}
    touched = set()
    for sha in full:
        touched.update(git('diff-tree', '--no-commit-id', '--name-only', '-r', '-m', '--root', sha, check=False).split())
    result = {}
    for path, lines in changed.items():
        if path not in touched:
            continue
        out = git('blame', '--porcelain', head, '--', path, check=False)
        theirs = set()
        for row in out.split('\n'):
            parts = row.split(' ')
            if len(parts) >= 3 and len(parts[0]) == 40 and parts[0] in full:
                try:
                    theirs.add(int(parts[2]))
                except ValueError:
                    pass
        hit = lines & theirs
        if hit:
            result[path] = hit
    return result


def changed_lines_ours(base, head, patches=None):
    """Changed lines of base..head that are ours: a line that equals the imported upstream snapshot is upstream's
    code, which we take as it is (an upstream release merge would otherwise lint all of Telegram's new code). Lines
    that a listed upstream patch commit wrote and nobody changed since (upstream-patches.txt) are upstream's too."""
    changed = changed_lines_commits(base, head)
    deletion_only = {p: lines for p, lines in changed.items() if not lines}
    for imported in upstream_imports(base, head):
        theirs = changed_lines_commits(imported, head)
        changed = {p: l & theirs.get(p, set()) for p, l in changed.items()}
        changed = {p: l for p, l in changed.items() if l}
    patched = lines_blamed_on(upstream_patch_commits() if patches is None else patches, head, changed)
    changed = {p: l - patched.get(p, set()) for p, l in changed.items()}
    return {**deletion_only, **{p: l for p, l in changed.items() if l}}


# --- Violations ------------------------------------------------------------------

def declared_wide_before(source_lines, name, line):
    """True when `name` is declared with a 64-bit or floating type before `line` (1-based)."""
    escaped = re.escape(name)
    patterns = [
        re.compile(r'\b' + escaped + r'\s*:\s*' + WIDE_TYPES + r'\b(?!\.)'),
        re.compile(r'\b(?:let|var)\s+' + escaped + r'\s*=\s*' + WIDE_TYPES + r'\('),
    ]
    for text in source_lines[:max(0, line - 1)]:
        if any(p.search(text) for p in patterns):
            return True
    return False


def filter_violations(violations, changed, sources, entries=None):
    """Keeps violations on changed lines and applies the repo's adjustments.

    violations: dicts with path (repo-relative), line, character, severity ('error'/'warning'), rule_id, reason.
    sources: path -> list of source lines.
    """
    if entries is None:
        entries = reviews.read(os.path.join(LINT_DIR, "reviewed.json"))
    expired = {p: reviews.expired(entries, p, lines) for p, lines in sources.items()}
    kept = []
    for v in violations:
        path = v['path']
        if path not in changed:
            continue
        if v['line'] not in changed[path] and v['rule_id'] not in expired.get(path, set()):
            continue
        if reviews.reviewed(entries, path, v['rule_id'], v['line'], sources.get(path, [])):
            continue
        v = dict(v)
        if v['rule_id'] == 'int32_timestamp_arithmetic':
            text = sources.get(v['path'], [])
            if 0 < v['line'] <= len(text):
                start = max(0, (v.get('character') or 1) - 1)
                match = re.match(r'\w+', text[v['line'] - 1][start:])
                if match and match.group(0) != 'Int32' and declared_wide_before(text, match.group(0), v['line']):
                    continue
        kept.append(v)
    kept.sort(key=lambda v: (v['path'], v['line'], v.get('character') or 0))
    return kept


def run_swiftlint(files, cwd):
    binary = os.environ.get('TG_SWIFTLINT', swiftlint_path())
    if not os.path.exists(binary):
        raise FileNotFoundError(binary)
    violations = []
    for i in range(0, len(files), 200):
        chunk = ['./' + path for path in files[i:i + 200]]
        result = subprocess.run(
            [binary, 'lint', '--quiet', '--no-cache', '--reporter', 'json', '--config', CONFIG] + chunk,
            cwd=cwd, capture_output=True, text=True)
        if result.returncode not in (0, 2):
            raise RuntimeError('swiftlint failed ({}): {}'.format(result.returncode, result.stderr.strip()))
        for item in json.loads(result.stdout or '[]'):
            path = os.path.relpath(os.path.realpath(item['file']), os.path.realpath(cwd))
            violations.append({
                'path': path,
                'line': item.get('line') or 0,
                'character': item.get('character'),
                'severity': (item.get('severity') or '').lower(),
                'rule_id': item.get('rule_id'),
                'reason': item.get('reason'),
            })
    return violations


def read_lines(path):
    with open(path, encoding='utf-8', errors='replace') as f:
        return f.read().splitlines()


def lint_changed(changed, commit=None):
    """Returns the kept violations. With `commit`, lints the files as committed there."""
    if not changed:
        return []
    if commit is None:
        entries = reviews.read(os.path.join(LINT_DIR, 'reviewed.json'))
    else:
        committed_config = git('cat-file', 'blob', f'{commit}:tools/dev/lint/swiftlint.yml')
        with open(CONFIG, encoding='utf-8') as config:
            if config.read() != committed_config:
                raise RuntimeError('swiftlint.yml differs from the pushed commit. Check out the reviewed configuration.')
        entries = reviews.committed(git, commit)
    review_paths = {entry['path'] for entry in entries}
    files = sorted(p for p, lines in changed.items() if lines or p in review_paths)
    if not files:
        return []
    if commit is None:
        cwd = ROOT
        for path in files:
            full = os.path.join(ROOT, path)
            if os.path.islink(full) or os.path.commonpath([os.path.realpath(ROOT), os.path.realpath(full)]) != os.path.realpath(ROOT):
                raise RuntimeError('Swift lint source must be a regular file within the checkout')
        sources = {p: read_lines(os.path.join(ROOT, p)) for p in files}
        return filter_violations(run_swiftlint(files, cwd), changed, sources, entries)
    work = tempfile.mkdtemp(prefix='tglint-')
    try:
        sources = {}
        for p in files:
            content = git('show', '{}:{}'.format(commit, p))
            dest = os.path.join(work, p)
            os.makedirs(os.path.dirname(dest), exist_ok=True)
            with open(dest, 'w', encoding='utf-8') as f:
                f.write(content)
            sources[p] = content.splitlines()
        return filter_violations(run_swiftlint(files, work), changed, sources, entries)
    finally:
        shutil.rmtree(work, ignore_errors=True)


def report(violations, strict):
    errors = 0
    for v in violations:
        if v['severity'] == 'error' or strict:
            errors += 1
        print('{}:{}:{}: {}: {} ({})'.format(v['path'], v['line'], v.get('character') or 1, v['severity'], v['reason'], v['rule_id']))
    return errors


def missing_swiftlint_message():
    return 'SwiftLint {} is not installed. Run: python3 tools/dev/lint/tglint.py install'.format(SWIFTLINT_VERSION)


_BUILD_SETTINGS = ('*Package.swift', '*.xcconfig', '*.pbxproj', '*BUILD', '*BUILD.bazel', '*.bzl', '*.bazelrc')
_HIDDEN_DIAGNOSTICS = re.compile(
    r'(?<![\w-])-(?:suppress-warnings|disable-availability-checking|Wno-everything|Wno-deprecated-declarations'
    r'|strict-concurrency(?:=| +)(?:minimal|targeted)|(?-i:w))(?![\w-])'
    r'|\b(?:SWIFT_SUPPRESS_WARNINGS|GCC_WARN_INHIBIT_ALL_WARNINGS)\s*=\s*"?\b(?:YES|true|1)\b'
    r'|\bSWIFT_STRICT_CONCURRENCY\s*=\s*"?\b(?:minimal|targeted)\b',
    re.IGNORECASE,
)


def hides_diagnostics(line):
    return not line.lstrip().startswith(('#', '//', '/*', '*')) and bool(_HIDDEN_DIAGNOSTICS.search(line))


def diagnostic_violations(base, tip=None):
    """Check additions in build settings, including new manifests that have not been staged."""
    diff = git('-c', 'core.quotePath=false', 'diff', '-U0', '--no-color', '--no-ext-diff', '--no-textconv',
               '--diff-filter=AM', '--no-renames', base, *([tip] if tip else []), '--', *_BUILD_SETTINGS)
    findings = []

    def check(path, row, text):
        if not path.startswith(EXCLUDED_PREFIXES) and hides_diagnostics(text):
            findings.append(dict(path=path, line=row, character=1, severity='error', rule_id='hidden_diagnostics',
                                 reason='Keep compiler diagnostics enabled and address the affected source.'))

    path = None
    row = None
    for line in diff.splitlines():
        if line.startswith('diff --git '):
            path = row = None
        elif row is None and line.startswith('+++ b/'):
            path = line[6:]
        elif path and line.startswith('@@ '):
            row = int(line.split(' +', 1)[1].split(',', 1)[0].split()[0])
        elif path and row is not None and line.startswith(('+', ' ')):
            if line.startswith('+'):
                check(path, row, line[1:])
            row += 1
    if tip is None:
        for name in git('ls-files', '--others', '--exclude-standard', '-z', '--', *_BUILD_SETTINGS).split('\0'):
            if not name or name.startswith(EXCLUDED_PREFIXES):
                continue
            full = os.path.join(ROOT, name)
            if os.path.islink(full) or not os.path.isfile(full):
                continue
            for number, text in enumerate(read_lines(full), 1):
                check(name, number, text)
    return findings


def cmd_lint(args):
    if args.commits:
        if '...' in args.commits or '..' not in args.commits:
            print('error: --commits takes A..B', file=sys.stderr)
            return 2
        base, _, head = args.commits.partition('..')
        changed = changed_lines_commits(base, head or 'HEAD')
        commit = head or 'HEAD'
    else:
        changed = changed_lines_worktree(args.base)
        commit = None
    try:
        violations = lint_changed(changed, commit)
    except FileNotFoundError:
        print('error: ' + missing_swiftlint_message(), file=sys.stderr)
        return 2
    violations.extend(diagnostic_violations(base if args.commits else args.base, commit))
    errors = report(violations, args.strict)
    print('tglint: {} changed Swift file(s), {} finding(s), {} blocking'.format(len(changed), len(violations), errors))
    return 1 if errors else 0


# --- Build flags -------------------------------------------------------------------

# Swift traps on overflow, failed force unwraps and bad casts unless these are set.
TRAP_REMOVING_FLAGS = r'-Ounchecked|-remove-runtime-asserts|-enforce-exclusivity=unchecked|-assert-config +Unchecked'


def find_trap_removing_flags(root=None):
    result = subprocess.run(
        ['git', 'grep', '-n', '-E', '-e', TRAP_REMOVING_FLAGS, '--', '*BUILD', '*BUILD.bazel', '*.bzl', '*.bazelrc',
         'build-system/Make/*.py', '*Package.swift', 'tools/dev/tg', ':!third-party'],
        cwd=root or ROOT, capture_output=True, text=True)
    return result.stdout.splitlines()


# --- Affected tests --------------------------------------------------------------

def package_of(path, root=None):
    """Nearest directory (repo-relative) with a BUILD file, or None."""
    root = root or ROOT
    directory = os.path.dirname(path)
    while True:
        for name in ('BUILD', 'BUILD.bazel'):
            if os.path.isfile(os.path.join(root, directory, name)):
                return directory
        if not directory:
            return None
        directory = os.path.dirname(directory)


def test_targets_in_package(package, root=None):
    root = root or ROOT
    for name in ('BUILD', 'BUILD.bazel'):
        build = os.path.join(root, package, name)
        if os.path.isfile(build):
            with open(build, encoding='utf-8', errors='replace') as f:
                text = f.read()
            break
    else:
        return []
    labels = []
    for kind, block in rule_blocks(text):
        if kind not in TEST_RULE_KINDS:
            continue
        name = re.search(r'\bname\s*=\s*"([^"]+)"', block)
        if name and not is_manual(block, text):
            labels.append('//{}:{}'.format(package, name.group(1)))
    return labels


def call_text(block):
    """The rule call at the start of `block`, up to its closing parenthesis: a block runs to the next top-level rule,
    which may be a list comprehension of rules (`[ios_unit_test(...) for ...]`) whose attributes are not this rule's."""
    depth = 0
    quote = None
    i = 0
    while i < len(block):
        c = block[i]
        if quote:
            if c == '\\':
                i += 1
            elif c == quote:
                quote = None
        elif c in '"\'':
            quote = c
        elif c == '#':
            end = block.find('\n', i)
            i = len(block) if end < 0 else end
            continue
        elif c == '(':
            depth += 1
        elif c == ')':
            depth -= 1
            if depth == 0:
                return block[:i + 1]
        i += 1
    return block


def is_manual(block, text):
    """Whether a test rule's `tags` hold "manual": Bazel leaves such a test out of wildcard runs, and so does the hook
    (they are run by hand, e.g. a test whose dependency a build switch leaves out). The value is evaluated against
    the BUILD file's module-level constants (booleans, flat lists); an expression that does not evaluate counts as not
    manual, so the test still runs."""
    tags = re.search(r'^\s*tags\s*=\s*(.+?),?\s*$', call_text(block), re.M)
    if not tags:
        return False
    constants = {}
    for name, value in re.findall(r'^(\w+)\s*=\s*(True|False|\[[^\]\n]*\])\s*$', text, re.M):
        try:
            constants[name] = ast.literal_eval(value)
        except (ValueError, SyntaxError):
            pass
    try:
        node = ast.parse(tags.group(1).strip(), mode="eval").body
        if isinstance(node, ast.IfExp):
            condition = constants.get(node.test.id) if isinstance(node.test, ast.Name) else ast.literal_eval(node.test)
            if not isinstance(condition, bool):
                return False
            node = node.body if condition else node.orelse
        value = constants.get(node.id) if isinstance(node, ast.Name) else ast.literal_eval(node)
    except (ValueError, SyntaxError, TypeError, RecursionError):
        return False
    return isinstance(value, (list, tuple)) and 'manual' in value


def rule_blocks(text):
    """Top-level rule calls of a BUILD file, as (kind, text)."""
    starts = [m for m in re.finditer(r'^([A-Za-z_]\w*)\(', text, re.M)]
    blocks = []
    for i, m in enumerate(starts):
        end = starts[i + 1].start() if i + 1 < len(starts) else len(text)
        blocks.append((m.group(1), text[m.start():end]))
    return blocks


def dependent_packages(package, root=None, tests_only=False):
    """Packages whose BUILD file names `//package:` or `//package"`.

    With tests_only, only those where a test rule or a testonly rule names it.
    """
    root = root or ROOT
    needles = ('//{}:'.format(package), '//{}"'.format(package))
    result = subprocess.run(['git', 'grep', '-l', '-F', '-e', needles[0], '-e', needles[1],
                             '--', '*BUILD', '*BUILD.bazel'],
                            cwd=root, capture_output=True, text=True)
    packages = []
    for build in result.stdout.splitlines():
        directory = os.path.dirname(build)
        if directory == package:
            continue
        if tests_only:
            with open(os.path.join(root, build), encoding='utf-8', errors='replace') as f:
                blocks = rule_blocks(f.read())
            if not any((kind in TEST_RULE_KINDS or re.search(r'\btestonly\s*=\s*True', body))
                       and any(n in body for n in needles) for kind, body in blocks):
                continue
        packages.append(directory)
    return sorted(set(packages))


def affected_tests(paths, root=None, all_dependents=None):
    """Tests of each changed package, plus tests that use it directly.

    Tests in other packages (a testonly library or test naming the package, or for a package
    without such tests, any dependent's tests) are added only when there are at most
    MAX_DEPENDENT_TESTS of them, unless all_dependents (or TG_PRE_PUSH_ALL_TESTS=1).
    """
    root = root or ROOT
    if all_dependents is None:
        all_dependents = os.environ.get('TG_PRE_PUSH_ALL_TESTS') == '1'
    tests = []
    notes = []
    packages = []
    for path in paths:
        package = package_of(path, root)
        if package and package not in packages:
            packages.append(package)
    for package in packages:
        own = test_targets_in_package(package, root)
        dependents = []
        for dependent in dependent_packages(package, root, tests_only=True):
            dependents.extend(test_targets_in_package(dependent, root))
        if not own and not dependents:
            for dependent in dependent_packages(package, root):
                dependents.extend(test_targets_in_package(dependent, root))
        tests.extend(own)
        if len(dependents) <= MAX_DEPENDENT_TESTS or all_dependents:
            tests.extend(dependents)
        else:
            notes.append('//{}: skipping {} test targets in other packages (TG_PRE_PUSH_ALL_TESTS=1 runs them)'.format(
                package, len(dependents)))
    unique = []
    for t in tests:
        if t not in unique:
            unique.append(t)
    return unique, notes


def python_suites(paths):
    suites = []
    if any(p.startswith('tools/dev/lint/') for p in paths):
        suites.append('tools/dev/lint/tests')
    if any(p.startswith('build-system/Make/') for p in paths):
        suites.append('build-system/Make/tests')
    if any(p in ('tools/dev/test_shards.py', 'build-system/bazel-utils/sharded_ios_unit_test.bzl')
           or p.startswith('tools/dev/tests/')
           or re.match(r'^submodules/(TelegramCore|Postbox)/(Tests/|BUILD$|test_shards\.bzl$)', p)
           for p in paths):
        suites.append('tools/dev/tests')
    if any(p.startswith('tools/dev/source-guards/') or
           (p.endswith(('.swift', '.metal')) and p.startswith(('submodules/', 'Telegram/'))) for p in paths):
        suites.append('tools/dev/source-guards')
    return suites


def worktree_changed_paths(base='HEAD'):
    paths = git('diff', '--name-only', '--no-renames', base).splitlines()
    paths += git('ls-files', '--others', '--exclude-standard').splitlines()
    return sorted(set(paths))


def cmd_affected_tests(args):
    paths = args.paths or worktree_changed_paths()
    tests, notes = affected_tests(paths)
    for note in notes:
        print('# ' + note, file=sys.stderr)
    for t in tests:
        print(t)
    return 0


# --- pre-push ----------------------------------------------------------------------

def push_base(remote, local_sha, remote_sha):
    """The commit the pushed range starts from, or None when it cannot be found."""
    if remote_sha != ZERO_SHA and subprocess.run(['git', 'cat-file', '-e', remote_sha + '^{commit}'],
                                                 cwd=ROOT, capture_output=True).returncode == 0:
        return git('merge-base', remote_sha, local_sha, check=False).strip() or remote_sha
    # New branch: start where it leaves what the remote already has.
    first = git('rev-list', '--reverse', local_sha, '--not', '--remotes=' + remote, check=False).split()
    if not first:
        return None
    parent = git('rev-parse', '--verify', '--quiet', first[0] + '^', check=False).strip()
    return parent or None


def parse_push_refs(text):
    refs = []
    for line in text.splitlines():
        parts = line.split()
        if len(parts) == 4:
            refs.append(tuple(parts))
    return refs


# A test target's bundle outputs (rules_apple): the .xctest, its zip and the unprocessed archive, about 1.5 GB for a UI
# module's debug test. A push that touches widely used modules affects ~100 such targets, which do not all fit on a
# small disk; below the cache policy's soft free-space floor the passed targets' bundles are removed after the run (all
# tests run in one bazel run, so not between tests). Bazel relinks a removed bundle when it is needed again. A failed
# target keeps its bundle.
def soft_free_floor_gb(root=None):
    path = os.path.join(root or ROOT, 'shared', 'cache-policy.json')
    try:
        with open(path) as f:
            return float(json.load(f)['free_space_gb']['soft'])
    except (OSError, ValueError, KeyError, TypeError):
        return 50.0


def free_disk_gb(path=None):
    return shutil.disk_usage(path or ROOT).free / 1024 ** 3


def bazel_bin_dirs(root=None):
    out = os.path.join(root or ROOT, 'bazel-out')
    if not os.path.isdir(out):
        return []
    return [os.path.join(out, c, 'bin') for c in sorted(os.listdir(out)) if os.path.isdir(os.path.join(out, c, 'bin'))]


def test_bundle_paths(label, bin_dirs):
    package, _, name = label.lstrip('/').partition(':')
    if not name:
        name = os.path.basename(package)
    prefix = name + '.__internal__.__test_bundle'
    shard = re.compile(re.escape(name) + r'_shard\d+(?:\.__internal__\.__test_bundle.*|\.xctest)$')
    paths = []
    for bin_dir in bin_dirs:
        base = os.path.join(bin_dir, package)
        if not os.path.isdir(base):
            continue
        for entry in sorted(os.listdir(base)):
            if entry.startswith(prefix) or entry == name + '.xctest' or shard.match(entry):
                paths.append(os.path.join(base, entry))
    return paths


def remove_output(path):
    """Bazel leaves its outputs read-only; make them writable first. Returns the bytes removed."""
    size = 0
    os.chmod(os.path.dirname(path), 0o755)
    if os.path.isdir(path) and not os.path.islink(path):
        for dirpath, dirnames, filenames in os.walk(path):
            os.chmod(dirpath, 0o755)
            for f in filenames:
                full = os.path.join(dirpath, f)
                if not os.path.islink(full):
                    size += os.path.getsize(full)
        shutil.rmtree(path, ignore_errors=True)
    elif os.path.lexists(path):
        if not os.path.islink(path):
            size = os.path.getsize(path)
        os.remove(path)
    return size


# A line of bazel's test summary: "//pkg:Name   PASSED in 3.1s", "(cached) PASSED", "FAILED in 4.0s", "FAILED TO
# BUILD", "NO STATUS", "TIMEOUT in 300.0s", "FLAKY, failed in 1 out of 2". The summary comes last, after the logs of the
# failed tests, so a later line for a label wins over an earlier one.
TEST_SUMMARY_LINE = re.compile(r'^(?:@@?)?(//\S+)\s+(?:\(cached\)\s+)?'
                               r'(PASSED|FLAKY|FAILED TO BUILD|FAILED|TIMEOUT|NO STATUS|INCOMPLETE|SKIPPED|REMOTE FAILURE)\b')
ANSI_ESCAPE = re.compile(r'\x1b\[[0-9;]*[A-Za-z]')


def canonical_label(label):
    """`//pkg/Name` and `@@//pkg/Name:Name` are `//pkg/Name:Name`, the form bazel's summary prints."""
    label = label.strip()
    if label.lstrip('@').startswith('//'):
        label = label.lstrip('@')
    package, colon, name = label.partition(':')
    if not colon:
        name = package.rsplit('/', 1)[-1]
    return package + ':' + name


def test_summary_statuses(output):
    statuses = {}
    for line in output.splitlines():
        match = TEST_SUMMARY_LINE.match(ANSI_ESCAPE.sub('', line))
        if match:
            statuses[canonical_label(match.group(1))] = match.group(2)
    return statuses


def sharded_status(statuses, label):
    """A sharded test (`sharded_ios_unit_test`) is a test_suite: the summary lists its shards (`<label>_shard1` ...), not
    the label. PASSED when every shard passed, the first other status otherwise, None when there are no shards."""
    shards = [status for name, status in sorted(statuses.items()) if re.fullmatch(re.escape(label) + r'_shard\d+', name)]
    if not shards:
        return None
    return 'PASSED' if all(s == 'PASSED' for s in shards) else next(s for s in shards if s != 'PASSED')


def failed_test_labels(labels, output, returncode):
    """The labels of one `tg test` run that did not pass. A label passed only when bazel's summary says PASSED (FLAKY,
    TIMEOUT, NO STATUS, FAILED TO BUILD fail), or when the run passed and the summary has no line for it. A failed run
    that names no failed label (Make.py stopped before bazel, bazel failed without a summary) fails every label."""
    statuses = test_summary_statuses(output)
    failed = []
    for label in labels:
        status = statuses.get(canonical_label(label))
        if status is None:
            status = sharded_status(statuses, canonical_label(label))
        if status == 'PASSED' or (status is None and returncode == 0):
            continue
        failed.append(label)
    if returncode != 0 and not failed:
        return list(labels)
    return failed


def run_streaming(command, cwd=ROOT, out=None):
    """Runs `command` with its output (stdout and stderr) passed through to `out` line by line as it comes. Returns the
    exit code and the output."""
    out = out or sys.stdout
    lines = []
    with subprocess.Popen(command, cwd=cwd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
                          errors='replace', bufsize=1) as process:
        for line in process.stdout:
            out.write(line)
            out.flush()
            lines.append(line)
    return process.returncode, ''.join(lines)


# tg test still checks the shared hard floor before every batch. Reserve 12 GiB
# for other build products and simulators. A large debug UI bundle can use
# 1.5 GiB. Grow in full rounds of Make.py's four test workers (6 GiB each).
LOW_DISK_TEST_BATCH = 8


def batch_size(free, floor):
    capacity = max(LOW_DISK_TEST_BATCH, int((free - 12) // 6) * 4)
    return min(capacity, 16) if free < floor else capacity


def run_tests(labels, free_gb=free_disk_gb, floor_gb=None, bin_dirs=bazel_bin_dirs, run_command=run_streaming):
    """Recalculate each batch with the current space. Retain the outputs of every failed target."""
    if not labels:
        return []  # `tg test` without a label runs the whole suite
    labels = list(labels)
    tg = os.path.join(ROOT, 'tools', 'dev', 'tg')
    floor = soft_free_floor_gb() if floor_gb is None else floor_gb
    failed = []
    start = 0
    while start < len(labels):
        size = batch_size(free_gb(), floor)
        batch = labels[start:start + size]
        start += len(batch)
        print('tglint: tg test ' + ' '.join(batch), flush=True)
        returncode, output = run_command([tg, 'test'] + batch)
        batch_failed = failed_test_labels(batch, output, returncode)
        failed += batch_failed
        if start < len(labels) or free_gb() < floor:
            # A compiler-gate failure must still reject the push. Retain failing
            # test bundles, but a confirmed pass can be cleaned independently.
            confirmed = set()
            if returncode and re.search(r'^Compiler diagnostics: [1-9][0-9]* unreviewed,', output, re.M):
                statuses = test_summary_statuses(output)
                confirmed = {label for label in batch if statuses.get(canonical_label(label)) == 'PASSED'}
            for label in batch:
                if label in batch_failed and label not in confirmed:
                    continue
                freed = sum(remove_output(p) for p in test_bundle_paths(label, bin_dirs()))
                if freed:
                    print('tglint: low disk: removed the test bundle of {} ({:.1f} GB)'.format(label, freed / 1024 ** 3),
                          flush=True)
    return failed


def run_python_suites(suites):
    failed = []
    for suite in suites:
        print('tglint: python3 -m unittest discover -s ' + suite, flush=True)
        if subprocess.run([sys.executable, '-m', 'unittest', 'discover', '-s', suite], cwd=ROOT).returncode != 0:
            failed.append(suite)
    return failed


def scrub_git_hook_environment(environ=os.environ):
    for name in [name for name in environ if name.startswith('GIT_')]:
        del environ[name]


# What check_accelerate.py reads from the superproject (its TARGETS): each crate's BUILD file and its pin. Only a push
# that changes something here can drop the `accelerate` feature.
ACCELERATE_PATHS = ('third-party/tinyasr/', 'third-party/tinylid/')


def accelerate_check_command(ranges):
    """tools/dev/native/check_accelerate.py over the tip of each pushed ref whose range changes tinyasr or tinylid
    (`ranges`: (base, tip) per pushed ref with new commits, from push_base). Each tip is checked once. A ref the remote
    already has, or a push that leaves both crates alone, is not checked: it cannot drop the feature, and an archived
    branch or tag from before the crates came in (13.5) has none to check. None when there is nothing to check."""
    revs = []
    for base, tip in ranges:
        if tip in revs:
            continue
        changed = git('diff', '--name-only', '--no-renames', base, tip, check=False).splitlines()
        if any(path.startswith(ACCELERATE_PATHS) for path in changed):
            revs.append(tip)
    script = os.path.join(ROOT, 'tools', 'dev', 'native', 'check_accelerate.py')
    if not revs or not os.path.exists(script):
        return None
    return [sys.executable, script, '--root', ROOT, '--quiet'] + [arg for rev in revs for arg in ('--rev', rev)]


def cmd_pre_push(args):
    if os.environ.get('TG_PRE_PUSH') == '0':
        return 0
    pushed = sys.stdin.read()
    scrub_git_hook_environment()
    refs = parse_push_refs(pushed)
    parity_script = os.path.join(ROOT, 'tools', 'dev', 'parity', 'parity.py')
    if os.path.exists(parity_script) and subprocess.run([sys.executable, parity_script, 'push', '--root', ROOT, args.remote],
                                                        input=pushed, text=True).returncode != 0:
        return 1
    shared_script = os.path.join(ROOT, 'tools', 'dev', 'native', 'check_shared.py')
    if os.path.exists(shared_script) and subprocess.run([sys.executable, shared_script, '--side', 'ios', '--quiet'], cwd=ROOT).returncode != 0:
        print('tglint: shared library pins differ from shared/shared-libraries.json; push stopped (see the lines above)', file=sys.stderr)
        return 1
    # (ref, tip, base) of each pushed ref that is not a delete; base None: the remote already has every commit.
    pushes = [(local_ref, local_sha, push_base(args.remote, local_sha, remote_sha))
              for local_ref, local_sha, _, remote_sha in refs if local_sha != ZERO_SHA]
    accelerate = accelerate_check_command([(base, tip) for _, tip, base in pushes if base is not None])
    if accelerate and subprocess.run(accelerate, cwd=ROOT).returncode != 0:
        print('tglint: the accelerate feature of tinyasr or tinylid would drop out; push stopped (see the lines above)', file=sys.stderr)
        return 1
    all_paths = []
    blocking = 0
    range_paths = []
    for local_ref, local_sha, base in pushes:
        if base is None:
            print('tglint: {}: nothing new to check'.format(local_ref))
            continue
        print('tglint: checking {} ({}..{})'.format(local_ref, base[:10], local_sha[:10]))
        range_paths += git('diff', '--name-only', '--no-renames', base, local_sha, check=False).splitlines()
        try:
            violations = lint_changed(changed_lines_ours(base, local_sha), local_sha)
        except FileNotFoundError:
            print('error: ' + missing_swiftlint_message(), file=sys.stderr)
            return 1
        violations.extend(diagnostic_violations(base, local_sha))
        blocking += report(violations, os.environ.get('TG_LINT_STRICT') == '1')
        quality = os.path.join(ROOT, "tools/dev/lint/quality.py")
        if subprocess.run([sys.executable, "-B", quality, "--base", base, "--tip", local_sha, "--require-tools"], cwd=ROOT).returncode:
            return 1
        all_paths += git('diff', '--name-only', '--no-renames', base, local_sha).splitlines()
    if blocking:
        print('tglint: {} blocking lint finding(s); push stopped. Fix them, or push with --no-verify.'.format(blocking), file=sys.stderr)
        return 1
    note = changelog_reminder.reminder(range_paths)
    if note:
        print('tglint: ' + note, file=sys.stderr)
        if os.environ.get('TG_CHANGELOG_STRICT') == '1':
            return 1
    if os.environ.get('TG_PRE_PUSH_TESTS') == '0':
        return 0
    all_paths = sorted(set(all_paths))
    labels, notes = affected_tests(all_paths)
    for note in notes:
        print('tglint: ' + note)
    if labels and git('status', '--porcelain', '--untracked-files=no', check=False).strip():
        print('tglint: warning: the working tree has uncommitted changes; tests run on the working tree, not the pushed commits')
    failed = run_python_suites(python_suites(all_paths)) + run_tests(labels)
    if failed:
        print('tglint: failed: ' + ', '.join(failed), file=sys.stderr)
        return 1
    return 0


HOOK_MARKER = '# installed by tools/dev/lint/tglint.py'
HOOK_SCRIPT = '''#!/bin/sh
{marker}
# Runs the pre-push checks of the checkout being pushed from.
root="$(git rev-parse --show-toplevel)" || exit 1
if [ ! -x "$root/tools/dev/lint/pre-push" ]; then
  exit 0
fi
exec "$root/tools/dev/lint/pre-push" "$@"
'''.format(marker=HOOK_MARKER)


def cmd_install_hook(args):
    hooks = git('rev-parse', '--git-path', 'hooks').strip()
    hooks = hooks if os.path.isabs(hooks) else os.path.join(ROOT, hooks)
    path = os.path.join(hooks, 'pre-push')
    existing = None
    if os.path.exists(path):
        with open(path, encoding='utf-8', errors='replace') as f:
            existing = f.read()
    ours = existing is not None and HOOK_MARKER in existing
    if args.uninstall:
        if ours:
            os.remove(path)
            print('Removed ' + path)
        else:
            print('No tglint pre-push hook at ' + path)
        return 0
    if existing is not None and not ours:
        print('error: {} exists and is not ours; not replacing it'.format(path), file=sys.stderr)
        return 1
    os.makedirs(hooks, exist_ok=True)
    with open(path, 'w', encoding='utf-8') as f:
        f.write(HOOK_SCRIPT)
    os.chmod(path, 0o755)
    print('Installed ' + path)
    return 0


def main(argv):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest='command', required=True)
    sub.add_parser('install')
    lint = sub.add_parser('lint')
    lint.add_argument('--base', default='HEAD', help='compare the working tree with this revision')
    lint.add_argument('--commits', help='A..B: lint what B changes relative to A, as committed')
    lint.add_argument('--strict', action='store_true', help='warnings block too')
    tests = sub.add_parser('affected-tests')
    tests.add_argument('paths', nargs='*')
    push = sub.add_parser('pre-push')
    push.add_argument('remote')
    push.add_argument('url', nargs='?')
    hook = sub.add_parser('install-hook')
    hook.add_argument('--uninstall', action='store_true')
    args = parser.parse_args(argv)
    return {
        'install': cmd_install,
        'lint': cmd_lint,
        'affected-tests': cmd_affected_tests,
        'pre-push': cmd_pre_push,
        'install-hook': cmd_install_hook,
    }[args.command](args)


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
