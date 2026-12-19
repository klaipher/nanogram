#!/usr/bin/env python3
"""Balanced test shards for a sharded ios_unit_test (build-system/bazel-utils/sharded_ios_unit_test.bzl).

  test_shards.py generate --tests-dir DIR --var NAME --shards N --log test.log [--log more.log] --out FILE.bzl
  test_shards.py check --tests-dir DIR --bzl FILE.bzl --var NAME

`generate` weighs each XCTestCase class by the seconds its tests took in the given logs ("Test Case '-[Mod.Class
test]' passed (N seconds)"; per class the largest total over the logs; a class no log mentions weighs 1) and deals the
classes into N bins, heaviest first, onto the lightest bin. Bins 1..N-1 become explicit class lists; the last bin becomes
"every class except those of the other shards" (`-Class` entries), so a class added later runs in the last shard.
`check` fails when a shard entry names a class the sources do not have, or a class is in two shards.
"""

import argparse
import collections
import os
import re
import sys

CLASS_DECL = re.compile(r'^[ \t]*(?:(?:final|open|public|internal|private|fileprivate)\s+)*class\s+(\w+)\s*(?:<[^>]*>)?\s*:\s*([\w.]+)', re.M)
TEST_METHOD = re.compile(r'\bfunc\s+test\w*\s*\(')
TOP_DECL = re.compile(r'^(?:(?:final|open|public|internal|private|fileprivate)\s+)*(?:class|struct|enum|extension|protocol|actor)\s', re.M)
LOG_LINE = re.compile(r"Test Case '-\[(?:\S+\.)?(\w+) \w+\]' (?:passed|failed) \(([\d.]+) seconds\)")


def source_classes(tests_dir):
    """Names of the XCTestCase classes under `tests_dir` that have test methods (their own or an extension's)."""
    texts = []
    for root, _, files in os.walk(tests_dir):
        for name in sorted(files):
            if name.endswith('.swift'):
                with open(os.path.join(root, name), encoding='utf-8', errors='replace') as f:
                    texts.append(f.read())
    parents = {}
    for text in texts:
        for m in CLASS_DECL.finditer(text):
            parents.setdefault(m.group(1), m.group(2).split('.')[-1])

    def is_case(cls, seen=()):
        parent = parents.get(cls)
        if parent == 'XCTestCase':
            return True
        return parent is not None and cls not in seen and is_case(parent, seen + (cls,))

    with_tests = set()
    for text in texts:
        decls = [(m.start(), m.group(1)) for m in CLASS_DECL.finditer(text)]
        tops = [m.start() for m in TOP_DECL.finditer(text)] + [len(text)]
        for start, cls in decls:
            end = min(t for t in tops if t > start)
            if TEST_METHOD.search(text[start:end]):
                with_tests.add(cls)
        for m in re.finditer(r'^extension\s+(\w+)[^{]*\{', text, re.M):
            end = min(t for t in tops if t > m.start())
            if TEST_METHOD.search(text[m.start():end]):
                with_tests.add(m.group(1))
    return sorted(c for c in with_tests if is_case(c))


def class_seconds(logs):
    best = collections.defaultdict(float)
    for path in logs:
        total = collections.defaultdict(float)
        with open(path, encoding='utf-8', errors='replace') as f:
            for line in f:
                # XCTest status lines can be interleaved with buffered test output.
                for m in LOG_LINE.finditer(line):
                    total[m.group(1)] += float(m.group(2))
        for cls, seconds in total.items():
            best[cls] = max(best[cls], seconds)
    return best


def deal(classes, seconds, count):
    """Bins 0..count-1 of class names, balanced by weight."""
    bins = [[] for _ in range(count)]
    loads = [0.0] * count
    for cls in sorted(classes, key=lambda c: (-seconds.get(c, 1.0), c)):
        i = loads.index(min(loads))
        bins[i].append(cls)
        loads[i] += seconds.get(cls, 1.0)
    return bins, loads


def filters(bins):
    explicit = [sorted(b) for b in bins[:-1]]
    skipped = sorted(c for b in explicit for c in b)
    return [','.join(b) for b in explicit] + [','.join('-' + c for c in skipped)]


def read_shards(bzl, var):
    with open(bzl, encoding='utf-8') as f:
        text = f.read()
    m = re.search(r'^' + re.escape(var) + r'\s*=\s*\[(.*?)\n\]', text, re.M | re.S)
    if not m:
        raise ValueError('{} has no list {}'.format(bzl, var))
    return re.findall(r'^\s*"([^"]*)",\s*$', m.group(1), re.M)


def problems(classes, shards):
    """Why `shards` (the filter strings) do not cover `classes` exactly once; empty when they do."""
    found = []
    if not shards:
        return ['no shards']
    entry = re.compile(r'^-?[A-Za-z_]\w*$')
    for i, shard in enumerate(shards):
        for item in shard.split(','):
            if not entry.match(item):
                found.append('shard {}: invalid entry {!r}'.format(i + 1, item))
    explicit = collections.Counter()
    for shard in shards[:-1]:
        for item in shard.split(','):
            if item.startswith('-'):
                found.append('shard with a skip entry is not the last: ' + item)
            explicit[item] += 1
    last = shards[-1].split(',')
    if not all(item.startswith('-') for item in last):
        found.append('the last shard must list only `-Class` entries')
    skipped = {item[1:] for item in last}
    if len(skipped) != len(last):
        found.append('duplicate exclusion')
    known = set(classes)
    for cls, n in explicit.items():
        if cls not in known:
            found.append('class {} is in a shard but not in the test sources (regenerate)'.format(cls))
    for cls in known:
        if explicit[cls] > 1:
            found.append('class {} is in {} shards'.format(cls, explicit[cls]))
        in_last = cls not in skipped
        if explicit[cls] == 0 and not in_last:
            found.append('class {} is skipped by the last shard but in no other'.format(cls))
        if explicit[cls] > 0 and in_last:
            found.append('class {} runs in an explicit shard and in the last'.format(cls))
    for cls in skipped:
        if cls not in explicit:
            found.append('last shard skips {}, which no other shard lists'.format(cls))
    return found


def execution_problems(shards, logs):
    """Check what XCTest actually ran. Logic tests can silently ignore skip_tests."""
    if len(shards) != len(logs):
        return ['one test.log per shard is required, in shard order']
    failures = []
    seen = set()
    for index, (shard, path) in enumerate(zip(shards, logs), 1):
        with open(path, encoding='utf-8', errors='replace') as f:
            text = f.read()
        classes = set(re.findall(r"^Test Case '-\[(?:\S+\.)?(\w+) \w+\]' started", text, re.M))
        entries = set(shard.split(','))
        unexpected = classes & {entry[1:] for entry in entries} if shard.startswith('-') else classes - entries
        if not classes:
            failures.append('shard {}: no XCTest cases found'.format(index))
        if unexpected or seen & classes:
            failures.append('shard {}: unexpected or repeated classes: {}'.format(index, sorted(unexpected | (seen & classes))))
        seen.update(classes)
    return failures


def cmd_generate(args):
    classes = source_classes(args.tests_dir)
    seconds = class_seconds(args.log)
    bins, loads = deal(classes, seconds, args.shards)
    lines = ['# Generated by tools/dev/test_shards.py. See docs/build-and-test.md to rebalance.',
             '{} = ['.format(args.var)]
    for f in filters(bins):
        lines.append('    "{}",'.format(f))
    lines.append(']')
    with open(args.out, 'w', encoding='utf-8') as f:
        f.write('\n'.join(lines) + '\n')
    for i, (b, load) in enumerate(zip(bins, loads)):
        print('shard {}: {} classes, {:.0f} s'.format(i + 1, len(b), load))


def cmd_check(args):
    found = problems(source_classes(args.tests_dir), read_shards(args.bzl, args.var))
    if args.log:
        found.extend(execution_problems(read_shards(args.bzl, args.var), args.log))
    for p in found:
        print(p)
    return 1 if found else 0


def main():
    parser = argparse.ArgumentParser()
    sub = parser.add_subparsers(dest='command', required=True)
    g = sub.add_parser('generate')
    g.add_argument('--tests-dir', required=True)
    g.add_argument('--var', required=True)
    g.add_argument('--shards', type=int, required=True)
    g.add_argument('--log', action='append', required=True)
    g.add_argument('--out', required=True)
    c = sub.add_parser('check')
    c.add_argument('--tests-dir', required=True)
    c.add_argument('--bzl', required=True)
    c.add_argument('--log', action='append')
    c.add_argument('--var', required=True)
    args = parser.parse_args()
    if args.command == 'generate':
        cmd_generate(args)
        return 0
    return cmd_check(args)


if __name__ == '__main__':
    sys.exit(main())
