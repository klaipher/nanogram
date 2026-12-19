"""The sharded test suites list every test class exactly once (the last shard by exclusion) and the lists are valid.

Run: python3 -m unittest discover -s tools/dev/tests -p 'test_test_shards.py' -v
"""

import ast
import os
import sys
import tempfile
import unittest

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), '..', '..', '..'))
sys.path.insert(0, os.path.join(ROOT, 'tools', 'dev'))

import test_shards  # noqa: E402

SUITES = [
    ('submodules/TelegramCore', 'TELEGRAM_CORE_TEST_SHARDS'),
    ('submodules/Postbox', 'POSTBOX_TEST_SHARDS'),
]


class ShardListsTest(unittest.TestCase):
    def test_every_class_runs_in_exactly_one_shard(self):
        for package, var in SUITES:
            with self.subTest(package=package):
                classes = test_shards.source_classes(os.path.join(ROOT, package, 'Tests'))
                self.assertGreater(len(classes), 20)
                shards = test_shards.read_shards(os.path.join(ROOT, package, 'test_shards.bzl'), var)
                self.assertGreaterEqual(len(shards), 3)
                self.assertEqual(test_shards.problems(classes, shards), [],
                                 'regenerate with tools/dev/test_shards.py generate (docs/build-and-test.md)')

    def test_one_machine_splits_the_same_bundle_and_keeps_the_filter_target_manual(self):
        directory = os.path.join(ROOT, 'submodules/TelegramCore')
        shards = test_shards.read_shards(os.path.join(directory, 'test_shards.bzl'), 'TELEGRAM_CORE_TEST_SHARDS')
        self.assertEqual(len(shards), 4)
        with open(os.path.join(directory, 'BUILD'), encoding='utf-8') as source:
            rules = ast.parse(source.read()).body
        name = 'TelegramCoreTestsOneMachine'
        targets = {}
        for statement in rules:
            if not isinstance(statement, ast.Expr) or not isinstance(statement.value, ast.Call):
                continue
            call = statement.value
            args = {kw.arg: kw.value for kw in call.keywords}
            if 'name' in args and ast.literal_eval(args['name']) in (name, name + 'Unsharded'):
                targets[ast.literal_eval(args['name'])] = (call.func.id, args)
        self.assertEqual(set(targets), {name, name + 'Unsharded'})
        for _, args in targets.values():
            self.assertEqual(ast.literal_eval(args['deps']), [':TelegramCoreTestsLib'])
            self.assertEqual(ast.literal_eval(args['env']), {'LEAN_SYNC_CORE': '1', 'LEAN_SYNC_ONE_MACHINE': '1'})
        kind, suite = targets[name]
        self.assertEqual(kind, 'sharded_ios_unit_test')
        self.assertEqual(suite['shards'].id, 'TELEGRAM_CORE_TEST_SHARDS')
        self.assertNotIn('tags', suite)
        kind, manual = targets[name + 'Unsharded']
        self.assertEqual(kind, 'ios_unit_test')
        self.assertEqual(ast.literal_eval(manual['tags']), ['manual'])

    def test_the_last_shard_is_the_exclusion_of_the_others(self):
        for package, var in SUITES:
            shards = test_shards.read_shards(os.path.join(ROOT, package, 'test_shards.bzl'), var)
            explicit = {c for s in shards[:-1] for c in s.split(',')}
            self.assertEqual({c[1:] for c in shards[-1].split(',')}, explicit)

    def test_a_runner_that_ignores_skips_is_detected(self):
        with tempfile.TemporaryDirectory() as tmp:
            logs = [os.path.join(tmp, name) for name in ('first', 'last')]
            for path, cls in zip(logs, ['A', 'New']):
                with open(path, 'w') as f:
                    f.write("Test Case '-[Mod.{} testExample]' started.\n".format(cls))
            self.assertEqual(test_shards.execution_problems(['A', '-A'], logs), [])
            with open(logs[1], 'a') as f:
                f.write("Test Case '-[Mod.A testExample]' started.\n")
            self.assertTrue(test_shards.execution_problems(['A', '-A'], logs))

    def test_checker_catches_problems(self):
        classes = ['A', 'B', 'C']
        self.assertEqual(test_shards.problems(classes, ['A', '-A']), [])
        self.assertTrue(test_shards.problems(classes, ['A/testOne', '-A']))
        self.assertTrue(test_shards.problems(classes, ['A', '-A,-A']))
        self.assertTrue(test_shards.problems(classes, ['A', 'A', '-A']))        # in two shards
        self.assertTrue(test_shards.problems(classes, ['A,Gone', '-A,-Gone']))  # not in the sources
        self.assertTrue(test_shards.problems(classes, ['A', '-B']))             # exclusion differs
        self.assertTrue(test_shards.problems(classes, ['A', 'B']))              # last shard not exclusions
        self.assertTrue(test_shards.problems(classes, ['A b', '-A']))           # invalid entry

    def test_sources_are_scanned_through_base_classes_and_extensions(self):
        with tempfile.TemporaryDirectory() as tmp:
            with open(os.path.join(tmp, 'T.swift'), 'w') as f:
                f.write('class Base: XCTestCase {\n    func helper() {}\n}\n'
                        'final class OneTests: Base {\n    func testOne() {}\n}\n'
                        'final class TwoTests: XCTestCase {}\n'
                        'extension TwoTests {\n    func testTwo() {}\n}\n'
                        'final class NotATest: NSObject {\n    func testX() {}\n}\n')
            self.assertEqual(test_shards.source_classes(tmp), ['OneTests', 'TwoTests'])

    def test_timings_survive_interleaved_output(self):
        with tempfile.TemporaryDirectory() as tmp:
            first, other = (os.path.join(tmp, name) for name in ("first", "other"))
            with open(first, "w") as f:
                f.write("Test Case '-[Mod.A testStart]' started.\n")
                f.write("Test Case '-[Mod.A testStart]' passed (0.25 seconds).\n")
                f.write("logTest Case '-[Mod.A testSlow]' passed (9.75 seconds).more log\n")
                f.write("log Test Case '-[Mod.B testError]' failed (1.0 seconds)."
                        "Test Case '-[Mod.B testPass]' passed (0.25 seconds).\n")
            with open(other, "w") as f:
                f.write("Test Case '-[A testOther]' passed (3.0 seconds).\n")
            self.assertEqual(test_shards.class_seconds([first, other]), {"A": 10.0, "B": 1.25})

    def test_generate_balances_and_keeps_unknown_classes_in_the_last_shard(self):
        seconds = {'A': 100.0, 'B': 60.0, 'C': 50.0, 'D': 5.0}
        bins, _ = test_shards.deal(['A', 'B', 'C', 'D', 'New'], seconds, 3)
        shards = test_shards.filters(bins)
        self.assertEqual(test_shards.problems(['A', 'B', 'C', 'D', 'New'], shards), [])
        self.assertEqual(sorted(len(b) for b in bins)[0], 1)


if __name__ == '__main__':
    unittest.main()
