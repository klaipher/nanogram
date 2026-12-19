"""Tests for tools/dev/lint/tglint.py. Run: python3 -m unittest discover -s tools/dev/lint/tests

The SwiftLint tests are skipped when the pinned SwiftLint is not installed (tglint.py install).
"""

import importlib.util
import io
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))

import tglint  # noqa: E402

FIXTURES = os.path.join(HERE, 'fixtures')
HAVE_SWIFTLINT = os.path.exists(os.environ.get('TG_SWIFTLINT', tglint.swiftlint_path()))


def run(cmd, cwd):
    subprocess.run(cmd, cwd=cwd, check=True, capture_output=True, text=True)


def make_repo():
    path = tempfile.mkdtemp(prefix='tglint-test-')
    run(['git', 'init', '-q', '-b', 'main'], path)
    run(['git', 'config', 'user.email', 't@example.com'], path)
    run(['git', 'config', 'user.name', 't'], path)
    run(['git', 'config', 'commit.gpgsign', 'false'], path)
    return path


def write(root, rel, text):
    full = os.path.join(root, rel)
    os.makedirs(os.path.dirname(full), exist_ok=True)
    with open(full, 'w') as f:
        f.write(text)


def commit_all(root, message='c'):
    run(['git', 'add', '-A'], root)
    run(['git', 'commit', '-q', '-m', message], root)
    return subprocess.run(['git', 'rev-parse', 'HEAD'], cwd=root, check=True, capture_output=True, text=True).stdout.strip()


def fixture(name):
    with open(os.path.join(FIXTURES, name)) as f:
        return f.read()


class RepoTestCase(unittest.TestCase):
    def setUp(self):
        self.repo = make_repo()
        self.addCleanup(shutil.rmtree, self.repo, True)
        patcher = mock.patch.object(tglint, 'ROOT', self.repo)
        patcher.start()
        self.addCleanup(patcher.stop)


class HookEnvironmentTests(unittest.TestCase):
    def check_new_repository_under_hook_environment(self, scrub):
        repo = make_repo()
        worktree = tempfile.mkdtemp(prefix='tglint-worktree-')
        scratch = tempfile.mkdtemp(prefix='tglint-scratch-')
        for path in (repo, worktree, scratch):
            self.addCleanup(shutil.rmtree, path, True)
        os.rmdir(worktree)
        run(['git', '-c', 'user.name=t', '-c', 'user.email=t@t', 'commit', '-q', '--allow-empty', '-m', 'base'], repo)
        run(['git', 'worktree', 'add', '-q', '--detach', worktree], repo)
        environment = dict(os.environ, GIT_DIR=os.path.join(repo, '.git', 'worktrees', os.path.basename(worktree)))
        if scrub:
            tglint.scrub_git_hook_environment(environment)
        subprocess.run(['git', 'init', '-q', os.path.join(scratch, 'new')], cwd=scratch, env=environment, capture_output=True)
        return subprocess.run(['git', 'config', '--get', 'core.bare'], cwd=repo, capture_output=True, text=True).stdout.strip()

    def test_a_push_from_a_worktree_reinitialises_the_repository_without_the_scrub(self):
        self.assertEqual(self.check_new_repository_under_hook_environment(scrub=False), 'true')

    def test_a_test_repository_made_under_the_hook_leaves_the_pushing_repository_alone(self):
        self.assertEqual(self.check_new_repository_under_hook_environment(scrub=True), 'false')


class DiffParsingTests(unittest.TestCase):
    def test_added_and_changed_lines(self):
        diff = '\n'.join([
            'diff --git a/A.swift b/A.swift',
            '--- a/A.swift',
            '+++ b/A.swift',
            '@@ -3 +3 @@',
            '@@ -10,0 +11,2 @@',
            '@@ -20,3 +22,0 @@',
            'diff --git a/New.swift b/New.swift',
            '--- /dev/null',
            '+++ b/New.swift',
            '@@ -0,0 +1,3 @@',
            'diff --git a/Gone.swift b/Gone.swift',
            '--- a/Gone.swift',
            '+++ /dev/null',
            '@@ -1,2 +0,0 @@',
        ])
        self.assertEqual(tglint.parse_unified_diff(diff), {'A.swift': {3, 11, 12}, 'New.swift': {1, 2, 3}})

    def test_vendored_paths_are_not_linted(self):
        self.assertFalse(tglint.is_lintable('third-party/libprisma/X.swift'))
        self.assertFalse(tglint.is_lintable('submodules/A/README.md'))
        self.assertTrue(tglint.is_lintable('submodules/A/Sources/A.swift'))


class BuildDiagnosticsTests(RepoTestCase):
    def test_checks_only_added_build_settings_in_the_requested_snapshot(self):
        name = 'App/Project.xcconfig'
        write(self.repo, name, 'SWIFT_SUPPRESS_WARNINGS = YES\n// unchanged\n')
        base = commit_all(self.repo)
        write(self.repo, name, 'SWIFT_SUPPRESS_WARNINGS = YES\n// unchanged\nGCC_WARN_INHIBIT_ALL_WARNINGS = YES\n')
        bad = commit_all(self.repo)
        write(self.repo, name, 'SWIFT_SUPPRESS_WARNINGS = YES\n// unchanged\n')
        self.assertEqual(tglint.diagnostic_violations(base), [])
        found = tglint.diagnostic_violations(base, bad)
        self.assertEqual([(x['path'], x['line'], x['severity']) for x in found], [(name, 3, 'error')])

    def test_new_manifest_and_vendor_boundary(self):
        write(self.repo, 'README', 'base')
        base = commit_all(self.repo)
        write(self.repo, 'App/Package.swift', 'let flags = ["-suppress-warnings"]\n')
        write(self.repo, 'third-party/Library/BUILD', 'copts = ["-w"]\n')
        found = tglint.diagnostic_violations(base)
        self.assertEqual([(x['path'], x['line']) for x in found], [('App/Package.swift', 1)])


class FilterTests(unittest.TestCase):
    def violation(self, line, rule='int32_timestamp_arithmetic', path='submodules/A/Sources/A.swift', character=1, severity='error'):
        return {'path': path, 'line': line, 'character': character, 'severity': severity, 'rule_id': rule, 'reason': 'r'}

    def test_only_changed_lines_are_kept(self):
        source = {'submodules/A/Sources/A.swift': ['until + 1', 'until + 1']}
        kept = tglint.filter_violations([self.violation(1), self.violation(2)], {'submodules/A/Sources/A.swift': {2}}, source)
        self.assertEqual([v['line'] for v in kept], [2])

    def test_name_declared_wide_earlier_is_dropped(self):
        lines = [
            'func until(_ second: Int64) -> Double { 0 }',
            'let statusTimestamp = Int64(statusTimestamp)',
            'let x = until(statusTimestamp + 1)',
            'let y = until(second + 1)',
        ]
        path = 'submodules/A/Sources/A.swift'
        violations = [self.violation(3, character=15), self.violation(4, character=15)]
        kept = tglint.filter_violations(violations, {path: {3, 4}}, {path: lines})
        # `statusTimestamp` was widened on line 2; `second` is only wide inside `until`, but the
        # file-level check cannot tell scopes apart and drops it too (documented limitation).
        self.assertEqual(kept, [])

    def test_int32_name_is_kept(self):
        lines = [
            'case let .present(statusTimestamp):',
            '    return until(statusTimestamp + 1)',
        ]
        path = 'submodules/A/Sources/A.swift'
        kept = tglint.filter_violations([self.violation(2, character=18)], {path: {2}}, {path: lines})
        self.assertEqual(len(kept), 1)

    def test_wide_declaration_after_the_use_does_not_count(self):
        lines = [
            'let a = lastActivity + 30',
            'var lastActivity: Int64 = 0',
        ]
        path = 'submodules/A/Sources/A.swift'
        kept = tglint.filter_violations([self.violation(1, character=9)], {path: {1}}, {path: lines})
        self.assertEqual(len(kept), 1)

    def test_crash_rules_keep_their_configured_severity_in_tests(self):
        path = 'submodules/A/Tests/ATests.swift'
        for rule in ('force_try', 'force_cast', 'force_unwrapping', 'implicitly_unwrapped_optional'):
            with self.subTest(rule=rule):
                kept = tglint.filter_violations([self.violation(1, rule=rule, path=path)], {path: {1}}, {path: ['x']})
                self.assertEqual(kept[0]['severity'], 'error')

    def test_build_diagnostics_cannot_be_hidden(self):
        for line in ('OTHER_SWIFT_FLAGS = $(inherited) -suppress-warnings',
                     'SWIFT_SUPPRESS_WARNINGS = YES', 'GCC_WARN_INHIBIT_ALL_WARNINGS = YES',
                     'build --copt=-Wno-deprecated-declarations',
                     'copts = ["-disable-availability-checking"]',
                     'SWIFT_STRICT_CONCURRENCY = minimal', 'flags = ["-strict-concurrency=minimal"]'):
            with self.subTest(line=line):
                self.assertTrue(tglint.hides_diagnostics(line))
        for line in ('// -suppress-warnings', '# -Wno-deprecated-declarations', 'SWIFT_SUPPRESS_WARNINGS = NO',
                     'SWIFT_STRICT_CONCURRENCY = complete', 'build --copt=-Wno-error=deprecated-declarations',
                     'OTHER_SWIFT_FLAGS = $(inherited) -warnings-as-errors'):
            self.assertFalse(tglint.hides_diagnostics(line), line)


class AffectedTestsTests(RepoTestCase):
    def test_own_tests_then_dependents(self):
        write(self.repo, 'submodules/A/BUILD', 'swift_library(\n    name = "A",\n)\n\nios_unit_test(\n    name = "ATests",\n    deps = [":ATestsLib"],\n)\n')
        write(self.repo, 'submodules/A/Sources/A.swift', '')
        write(self.repo, 'submodules/C/BUILD', 'objc_library(\n    name = "C",\n)\n')
        write(self.repo, 'submodules/C/Sources/C.c', '')
        write(self.repo, 'submodules/D/BUILD', 'swift_library(\n    name = "DTestsLib",\n    deps = ["//submodules/C:C"],\n)\n\nios_unit_test(\n    name = "DTests",\n)\n\ncc_test(\n    name = "DHostTests",\n)\n')
        write(self.repo, 'submodules/E/BUILD', 'swift_library(\n    name = "E",\n    deps = ["//submodules/A:A"],\n)\n')
        write(self.repo, 'submodules/F/BUILD', 'swift_library(\n    name = "FTestsLib",\n    testonly = True,\n    deps = ["//submodules/A:A"],\n)\n\nios_unit_test(\n    name = "FTests",\n)\n')
        write(self.repo, 'BUILD.bazel', '')
        write(self.repo, 'docs/x.md', '')
        commit_all(self.repo)
        tests, notes = tglint.affected_tests(
            ['submodules/A/Sources/A.swift', 'submodules/C/Sources/C.c', 'docs/x.md', 'submodules/A/Tests/ATests.swift'],
            root=self.repo, all_dependents=False)
        # A: its own tests and F's, whose testonly library uses A (E is not a test).
        # C: no tests of its own or in a testonly rule, so its dependents' tests.
        self.assertEqual(tests, ['//submodules/A:ATests', '//submodules/F:FTests', '//submodules/D:DTests', '//submodules/D:DHostTests'])
        self.assertEqual(notes, [])

    def test_tag_expressions_are_not_executed(self):
        block = 'cc_test(\n    tags = ["manual"] if "x".isalpha() else [],\n)'
        self.assertFalse(tglint.is_manual(block, ""))

    def test_manual_tests_are_left_out(self):
        # `manual` tests are run by hand (`bazel test` skips them in wildcards); the hook does the same. Tags may be a
        # literal list, a module-level name, or a conditional on module-level booleans.
        write(self.repo, 'submodules/M/BUILD',
              'dred_tags = ["manual"]\nENGINE = True\nOFF = False\n\n'
              'cc_test(\n    name = "Plain",\n)\n\n'
              'cc_test(\n    name = "Literal",\n    tags = ["manual", "exclusive"],\n)\n\n'
              'cc_test(\n    name = "Named",\n    tags = dred_tags,\n)\n\n'
              'cc_test(\n    name = "OnWhenEngine",\n    tags = [] if ENGINE else ["manual"],\n)\n\n'
              'cc_test(\n    name = "ManualWhenOff",\n    tags = [] if OFF else ["manual"],\n)\n\n'
              'cc_test(\n    name = "Unknown",\n    tags = some_macro(),\n)\n\n'
              'ios_unit_test(\n    name = "BeforeAComprehension",\n    deps = [":L"],\n)\n\n'
              '[ios_unit_test(\n    name = "Matrix" + v,\n    tags = ["manual"],\n) for v in ["1"]]\n')
        self.assertEqual(tglint.test_targets_in_package('submodules/M', root=self.repo),
                         ['//submodules/M:Plain', '//submodules/M:OnWhenEngine', '//submodules/M:Unknown',
                          '//submodules/M:BeforeAComprehension'])

    def test_many_dependents_are_capped(self):
        write(self.repo, 'submodules/Core/BUILD', 'swift_library(\n    name = "Core",\n)\n')
        for i in range(tglint.MAX_DEPENDENT_TESTS + 1):
            write(self.repo, 'submodules/U{}/BUILD'.format(i),
                  'swift_library(\n    name = "L",\n    testonly = True,\n    deps = ["//submodules/Core:Core"],\n)\n\nios_unit_test(\n    name = "T",\n)\n')
        commit_all(self.repo)
        tests, notes = tglint.affected_tests(['submodules/Core/Sources/Core.swift'], root=self.repo, all_dependents=False)
        self.assertEqual(tests, [])
        self.assertEqual(len(notes), 1)
        tests, _ = tglint.affected_tests(['submodules/Core/Sources/Core.swift'], root=self.repo, all_dependents=True)
        self.assertEqual(len(tests), tglint.MAX_DEPENDENT_TESTS + 1)

    def test_real_repo_mapping(self):
        root = os.path.abspath(os.path.join(HERE, '..', '..', '..', '..'))
        if not os.path.isdir(os.path.join(root, 'submodules', 'PeerPresenceStatusManager')):
            self.skipTest('not in the Telegram-iOS checkout')
        tests, _ = tglint.affected_tests([
            'submodules/PeerPresenceStatusManager/Sources/PeerPresenceStatusManager.swift',
            'submodules/TelegramUI/Components/AnimationCache/ImageDCT/Sources/SparseCoefficients.c',
        ], root=root, all_dependents=False)
        self.assertIn('//submodules/PeerPresenceStatusManager:PeerPresenceStatusManagerTests', tests)
        self.assertIn('//submodules/TelegramUI/Components/AnimationCache/ImageDCT:SparseCoefficientsSanitizerTests', tests)
        self.assertIn('//submodules/TelegramUI/Components/DCTAnimationCacheImpl:DCTAnimationCacheImplTests', tests)

    def test_shard_coverage_runs_when_sources_or_shards_change(self):
        for path in ('submodules/Postbox/Tests/File.swift', 'submodules/TelegramCore/Tests/StateSync/File.swift',
                     'submodules/TelegramCore/test_shards.bzl', 'submodules/Postbox/BUILD',
                     'tools/dev/test_shards.py', 'build-system/bazel-utils/sharded_ios_unit_test.bzl'):
            self.assertIn('tools/dev/tests', tglint.python_suites([path]), path)
        for package in ('Postbox', 'TelegramCore'):
            labels = tglint.test_targets_in_package('submodules/' + package, root=os.path.join(HERE, '../../../..'))
            self.assertIn('//submodules/{0}:{0}Tests'.format(package), labels)
            self.assertFalse(any('Unsharded' in label for label in labels))

    def test_python_suites(self):
        self.assertEqual(tglint.python_suites(['tools/dev/lint/tglint.py', 'build-system/Make/Make.py', 'a.swift']),
                         ['tools/dev/lint/tests', 'build-system/Make/tests'])

    def test_metal_changes_run_source_guards_once_without_a_swift_change(self):
        camera = 'submodules/TelegramUI/Components/CameraScreen/MetalResources/cameraScreen.metal'
        self.assertEqual(tglint.python_suites([camera]), ['tools/dev/source-guards'])
        self.assertEqual(tglint.python_suites(['Telegram/Shader.metal']), ['tools/dev/source-guards'])
        self.assertEqual(tglint.python_suites([camera, 'Telegram/Layer.swift']), ['tools/dev/source-guards'])
        self.assertEqual(tglint.python_suites(['third-party/Shader.metal', 'docs/demo.metal']), [])

    def test_python_suites_run_the_source_guards_for_swift_changes(self):
        self.assertEqual(tglint.python_suites(['submodules/ChatListUI/Sources/ChatListControllerNode.swift']), ['tools/dev/source-guards'])
        self.assertEqual(tglint.python_suites(['tools/dev/source-guards/test_hardened_media_readers.py']), ['tools/dev/source-guards'])
        self.assertEqual(tglint.python_suites(['README.md']), [])


class PushRangeTests(RepoTestCase):
    def setUp(self):
        super().setUp()
        write(self.repo, 'a.txt', '1')
        self.first = commit_all(self.repo)
        self.remote = tempfile.mkdtemp(prefix='tglint-remote-')
        self.addCleanup(shutil.rmtree, self.remote, True)
        run(['git', 'init', '-q', '--bare', self.remote], self.repo)
        run(['git', 'remote', 'add', 'origin', self.remote], self.repo)
        run(['git', 'push', '-q', 'origin', 'main'], self.repo)

    def test_existing_branch_starts_at_remote_commit(self):
        write(self.repo, 'a.txt', '2')
        head = commit_all(self.repo)
        self.assertEqual(tglint.push_base('origin', head, self.first), self.first)

    def test_new_branch_starts_where_it_leaves_the_remote(self):
        run(['git', 'switch', '-q', '-c', 'feature'], self.repo)
        write(self.repo, 'b.txt', '1')
        commit_all(self.repo)
        write(self.repo, 'b.txt', '2')
        head = commit_all(self.repo)
        self.assertEqual(tglint.push_base('origin', head, tglint.ZERO_SHA), self.first)

    def test_nothing_new(self):
        self.assertIsNone(tglint.push_base('origin', self.first, tglint.ZERO_SHA))

    def test_parse_refs(self):
        text = 'refs/heads/main {} refs/heads/main {}\n'.format('a' * 40, tglint.ZERO_SHA)
        self.assertEqual(tglint.parse_push_refs(text), [('refs/heads/main', 'a' * 40, 'refs/heads/main', tglint.ZERO_SHA)])


class AccelerateCheckTests(RepoTestCase):
    """The hook runs check_accelerate.py on the tip of a pushed ref only when the push changes tinyasr or tinylid (a
    BUILD file or a pin). A ref the remote already has, or a push that leaves both alone, cannot drop the feature; an
    archived pre-13.5 branch or tag never had the crates at all. Here the check is faked to fail, so a run shows."""

    def setUp(self):
        super().setUp()
        write(self.repo, 'README', '1')
        write(self.repo, 'tools/dev/native/check_accelerate.py', '# the hook runs a fake in these tests\n')
        self.old = commit_all(self.repo, 'before the speech crates')
        write(self.repo, 'third-party/tinyasr/BUILD', 'rust_library(name = "tinyasr_crate")\n')
        self.first = commit_all(self.repo, 'speech crates')
        self.remote = tempfile.mkdtemp(prefix='tglint-remote-')
        self.addCleanup(shutil.rmtree, self.remote, True)
        run(['git', 'init', '-q', '--bare', self.remote], self.repo)
        run(['git', 'remote', 'add', 'origin', self.remote], self.repo)
        run(['git', 'push', '-q', 'origin', 'main'], self.repo)
        self.script = os.path.join(self.repo, 'tools', 'dev', 'native', 'check_accelerate.py')

    def pre_push(self, *refs):
        """(exit status, the --rev lists check_accelerate.py ran with, stderr) of the hook for these pushed refs."""
        checked = []
        real_run = subprocess.run

        def fake_run(command, *args, **kwargs):
            if command[0] != sys.executable:
                return real_run(command, *args, **kwargs)
            if command[1] != self.script:
                return subprocess.CompletedProcess(command, 0)
            checked.append([command[i + 1] for i, part in enumerate(command) if part == '--rev'])
            return subprocess.CompletedProcess(command, 1)

        pushed = ''.join('{} {} {} {}\n'.format(*ref) for ref in refs)
        with mock.patch.object(tglint.subprocess, 'run', side_effect=fake_run), \
                mock.patch.object(tglint, 'scrub_git_hook_environment'), \
                mock.patch.object(sys, 'stdin', io.StringIO(pushed)), \
                mock.patch.dict(os.environ, {'TG_PRE_PUSH': '1', 'TG_PRE_PUSH_TESTS': '0'}), \
                mock.patch('sys.stdout', io.StringIO()), \
                mock.patch('sys.stderr', io.StringIO()) as stderr:
            os.environ.pop('TG_CHANGELOG_STRICT', None)
            code = tglint.cmd_pre_push(mock.Mock(remote='origin'))
        return code, checked, stderr.getvalue()

    def test_a_tag_on_a_commit_the_remote_has_is_not_checked(self):
        """An archive/* tag of a pre-13.5 branch: nothing new, and no crates to lose."""
        code, checked, _ = self.pre_push(('refs/tags/archive/old', self.old, 'refs/tags/archive/old', tglint.ZERO_SHA))
        self.assertEqual((code, checked), (0, []))

    def test_a_push_that_leaves_the_crates_alone_is_not_checked(self):
        run(['git', 'switch', '-q', '-c', 'feature', self.old], self.repo)
        write(self.repo, 'README', '2')
        head = commit_all(self.repo)
        code, checked, _ = self.pre_push(('refs/heads/feature', head, 'refs/heads/feature', tglint.ZERO_SHA))
        self.assertEqual((code, checked), (0, []))

    def test_a_build_change_is_checked_and_a_failure_stops_the_push(self):
        write(self.repo, 'third-party/tinyasr/BUILD', 'rust_library(name = "tinyasr_crate", crate_features = [])\n')
        head = commit_all(self.repo)
        code, checked, stderr = self.pre_push(('refs/heads/main', head, 'refs/heads/main', self.first))
        self.assertEqual((code, checked), (1, [[head]]))
        self.assertIn('accelerate', stderr)

    def test_a_pin_change_is_checked(self):
        run(['git', 'switch', '-q', '-c', 'bump'], self.repo)
        run(['git', 'update-index', '--add', '--cacheinfo', '160000,{},third-party/tinylid/tinylid'.format('b' * 40)],
            self.repo)
        run(['git', 'commit', '-q', '-m', 'tinylid: move the pin'], self.repo)  # not add -A: the pin has no checkout
        head = tglint.git('rev-parse', 'HEAD').strip()
        code, checked, _ = self.pre_push(('refs/heads/bump', head, 'refs/heads/bump', tglint.ZERO_SHA))
        self.assertEqual((code, checked), (1, [[head]]))

    def test_each_tip_is_checked_once_and_deletes_are_left_out(self):
        write(self.repo, 'third-party/tinyasr/BUILD', 'rust_library(name = "tinyasr_crate", crate_features = [])\n')
        head = commit_all(self.repo)
        code, checked, _ = self.pre_push(('refs/heads/main', head, 'refs/heads/main', self.first),
                                         ('refs/tags/t', head, 'refs/tags/t', tglint.ZERO_SHA),
                                         ('(delete)', tglint.ZERO_SHA, 'refs/heads/gone', self.old))
        self.assertEqual((code, checked), (1, [[head]]))

    def test_a_push_that_only_deletes_checks_nothing(self):
        code, checked, _ = self.pre_push(('(delete)', tglint.ZERO_SHA, 'refs/heads/gone', self.old))
        self.assertEqual((code, checked), (0, []))

    def test_the_hook_watches_every_path_the_check_reads(self):
        spec = importlib.util.spec_from_file_location(
            'check_accelerate', os.path.join(HERE, '..', '..', 'native', 'check_accelerate.py'))
        check_accelerate = importlib.util.module_from_spec(spec)
        with mock.patch.dict(sys.modules, {spec.name: check_accelerate}):
            spec.loader.exec_module(check_accelerate)
        for target in check_accelerate.TARGETS:
            for path in (target.build, target.submodule):
                self.assertTrue(path.startswith(tglint.ACCELERATE_PATHS), path)


class UpstreamImportRangeTests(RepoTestCase):
    """A pushed upstream release merge: only the lines that differ from the imported snapshot are ours to lint."""

    def test_lines_identical_to_the_upstream_import_are_not_ours(self):
        write(self.repo, 'submodules/P/Sources/P.swift', 'let a = 1\n')
        base = commit_all(self.repo)
        run(['git', 'checkout', '-q', '-b', 'upstream'], self.repo)
        write(self.repo, 'submodules/P/Sources/P.swift', 'let a = 1\nlet up = [1].first!\n')
        commit_all(self.repo, 'Import upstream Telegram-iOS release-x\n\nUpstream-Tag: release-x\nUpstream-Commit: abc')
        run(['git', 'checkout', '-q', 'main'], self.repo)
        write(self.repo, 'submodules/Q/Sources/Q.swift', 'let ours = [2].first!\n')
        commit_all(self.repo)
        run(['git', 'merge', '-q', '--no-edit', 'upstream'], self.repo)
        write(self.repo, 'submodules/P/Sources/P.swift', 'let a = 1\nlet up = [1].first!\nlet mine = [3].first!\n')
        head = commit_all(self.repo)
        self.assertEqual(tglint.changed_lines_ours(base, head),
                         {'submodules/P/Sources/P.swift': {3}, 'submodules/Q/Sources/Q.swift': {1}})

    def test_lines_a_listed_core_patch_wrote_are_not_ours_until_changed(self):
        write(self.repo, 'submodules/P/Sources/P.swift', 'let a = 1\n')
        base = commit_all(self.repo)
        write(self.repo, 'submodules/P/Sources/P.swift', 'let a = 1\nlet up = [1].first!\nlet up2 = [2].first!\n')
        patch = commit_all(self.repo, 'Core: apply Telegram for macOS core patch')
        write(self.repo, 'submodules/P/Sources/P.swift', 'let a = 1\nlet up = [1].first!\nlet up2 = [9].first!\nlet mine = [3].first!\n')
        head = commit_all(self.repo)
        self.assertEqual(tglint.changed_lines_ours(base, head, patches=[patch]),
                         {'submodules/P/Sources/P.swift': {3, 4}})
        self.assertEqual(tglint.changed_lines_ours(base, head, patches=[]),
                         {'submodules/P/Sources/P.swift': {2, 3, 4}})

    def test_without_an_import_every_changed_line_is_ours(self):
        write(self.repo, 'submodules/P/Sources/P.swift', 'let a = 1\n')
        base = commit_all(self.repo)
        write(self.repo, 'submodules/P/Sources/P.swift', 'let a = 1\nlet b = 2\n')
        head = commit_all(self.repo)
        self.assertEqual(tglint.changed_lines_ours(base, head), tglint.changed_lines_commits(base, head))


class InstallHookTests(RepoTestCase):
    def test_install_and_uninstall(self):
        args = mock.Mock(uninstall=False)
        with mock.patch('sys.stdout', io.StringIO()):
            self.assertEqual(tglint.cmd_install_hook(args), 0)
            hook = os.path.join(self.repo, '.git', 'hooks', 'pre-push')
            with open(hook) as f:
                self.assertIn(tglint.HOOK_MARKER, f.read())
            self.assertTrue(os.access(hook, os.X_OK))
            args.uninstall = True
            self.assertEqual(tglint.cmd_install_hook(args), 0)
            self.assertFalse(os.path.exists(hook))

    def test_foreign_hook_is_kept(self):
        write(self.repo, '.git/hooks/pre-push', '#!/bin/sh\necho mine\n')
        with mock.patch('sys.stderr', io.StringIO()):
            self.assertEqual(tglint.cmd_install_hook(mock.Mock(uninstall=False)), 1)
        with open(os.path.join(self.repo, '.git', 'hooks', 'pre-push')) as f:
            self.assertIn('echo mine', f.read())


class InstallTests(unittest.TestCase):
    def test_checksum_mismatch_installs_nothing(self):
        tools = tempfile.mkdtemp(prefix='tglint-tools-')
        self.addCleanup(shutil.rmtree, tools, True)
        with mock.patch.dict(os.environ, {'TG_TOOLS_DIR': tools}), \
                mock.patch('urllib.request.urlopen', return_value=io.BytesIO(b'not the release')), \
                mock.patch('sys.stdout', io.StringIO()), mock.patch('sys.stderr', io.StringIO()) as err:
            self.assertEqual(tglint.cmd_install(None), 1)
            self.assertIn('checksum mismatch', err.getvalue())
            self.assertFalse(os.path.exists(tglint.swiftlint_path()))
            self.assertEqual(os.listdir(tools), [])


class OverflowTrapsStayOnTests(RepoTestCase):
    """Swift traps on integer overflow unless built with -Ounchecked; keep it that way."""

    def test_detects_unchecked_flags(self):
        write(self.repo, 'submodules/A/BUILD', 'swift_library(\n    copts = ["-Ounchecked"],\n)\n')
        write(self.repo, 'third-party/x/BUILD', 'copts = ["-Ounchecked"]\n')
        commit_all(self.repo)
        self.assertEqual(tglint.find_trap_removing_flags(self.repo), ['submodules/A/BUILD:2:    copts = ["-Ounchecked"],'])

    def test_repo_keeps_traps(self):
        root = os.path.abspath(os.path.join(HERE, '..', '..', '..', '..'))
        if not os.path.exists(os.path.join(root, '.git')):
            self.skipTest('not in a git checkout')
        self.assertEqual(tglint.find_trap_removing_flags(root), [])


@unittest.skipUnless(HAVE_SWIFTLINT, 'SwiftLint not installed (python3 tools/dev/lint/tglint.py install)')
class SwiftLintRulesTests(RepoTestCase):
    """Runs the real config on the code that crashed at launch (2c51ac0d) and on its fix (aee7088e)."""

    def lint_new_file(self, rel, text):
        write(self.repo, 'README', '')
        commit_all(self.repo)
        write(self.repo, rel, text)
        return tglint.lint_changed(tglint.changed_lines_worktree('HEAD'))

    def test_file_wide_swiftlint_disable_is_blocked(self):
        violations = self.lint_new_file('submodules/P/Sources/P.swift', '// swiftlint:disable all\nlet text = "message"\n')
        self.assertTrue(any(v['rule_id'] == 'blanket_disable_command' and v['severity'] == 'error' for v in violations))

    def test_unused_setter_is_detected(self):
        violations = self.lint_new_file('submodules/P/Sources/P.swift', 'class Box { var x: Int { get { 0 } set { print(x) } } }\n')
        self.assertTrue(any(v['rule_id'] == 'unused_setter_value' for v in violations))

    def test_launch_crash_code_is_blocked(self):
        violations = self.lint_new_file('submodules/P/Sources/P.swift', fixture('presence_2c51ac0d.swift.txt'))
        overflow = [v['line'] for v in violations if v['rule_id'] == 'int32_timestamp_arithmetic' and v['severity'] == 'error']
        # until(statusTimestamp + 1), until(statusTimestamp + 31), lastActivity + 30, until(activeUntil + 1)
        self.assertEqual(overflow, [27, 37, 46, 48])
        conversions = [v['line'] for v in violations if v['rule_id'] == 'narrowing_integer_conversion']
        self.assertEqual(conversions, [22])  # let now = Int32(timestamp)

    def test_fix_passes(self):
        violations = self.lint_new_file('submodules/P/Sources/P.swift', fixture('presence_aee7088e.swift.txt'))
        self.assertEqual([v for v in violations if v['severity'] == 'error'], [])

    def test_only_changed_lines_of_existing_code(self):
        write(self.repo, 'submodules/P/Sources/P.swift', 'func f(_ until: Int32) -> Int32 {\n    return until + 1\n}\n')
        commit_all(self.repo)
        write(self.repo, 'submodules/P/Sources/P.swift', 'func f(_ until: Int32) -> Int32 {\n    return until + 1\n}\nlet x = [1].first!\n')
        violations = tglint.lint_changed(tglint.changed_lines_worktree('HEAD'))
        self.assertEqual([(v['line'], v['rule_id']) for v in violations], [(4, 'force_unwrapping')])

    def test_committed_content_is_linted(self):
        with open(tglint.CONFIG, encoding='utf-8') as config:
            write(self.repo, 'tools/dev/lint/swiftlint.yml', config.read())
        write(self.repo, 'README', '')
        base = commit_all(self.repo)
        write(self.repo, 'submodules/P/Sources/P.swift', 'let a = try! f()\n')
        head = commit_all(self.repo)
        write(self.repo, 'submodules/P/Sources/P.swift', 'let a = 1\n')  # uncommitted fix is not what is pushed
        violations = tglint.lint_changed(tglint.changed_lines_commits(base, head), head)
        self.assertEqual([(v['line'], v['rule_id'], v['severity']) for v in violations], [(1, 'force_try', 'error')])

    def test_force_operations_and_precision(self):
        source = '\n'.join([
            'import Foundation',
            'func f(_ any: Any, _ s: String?, _ d: Double, _ messageTimestamp: Int32) throws -> Int32 {',
            '    let a = any as! Int',                                  # 3 force_cast
            '    let b = try! JSONSerialization.data(withJSONObject: [])',  # 4 force_try
            '    let c = s!',                                            # 5 force_unwrapping
            '    let e = messageTimestamp + 86400',                       # 6 overflow
            '    let g = Int32(d)',                                      # 7 conversion
            '    let h = Int32(clamping: Int64(d))',                     # 8 ok
            '    let i = Int32(exactly: d) ?? 0',                        # 9 ok
            '    let j = d + 1.0',                                       # 10 ok: floating literal
            '    // until + 1 in a comment',                             # 11 ok
            '    let k = "timestamp + 1"',                               # 12 ok: string
            '    let l = Int64(messageTimestamp) + 1',                   # 13 ok: widened
            '    let m = Int32(Date().timeIntervalSince1970) + 30',      # 14 overflow (and conversion)
            '    let n = update + 1',                                    # 15 ok: not a timestamp name
            '    let o = Int32(5)',                                      # 16 ok: literal
            '    _ = (a, b, c, e, g, h, i, j, k, l, m, n, o)',
            '    return 0',
            '}',
            'let update = 1',
        ])
        violations = self.lint_new_file('submodules/P/Sources/P.swift', source)
        found = sorted((v['line'], v['rule_id']) for v in violations)
        self.assertEqual(found, [
            (3, 'force_cast'),
            (4, 'force_try'),
            (5, 'force_unwrapping'),
            (6, 'int32_timestamp_arithmetic'),
            (7, 'narrowing_integer_conversion'),
            (14, 'int32_timestamp_arithmetic'),
            (14, 'narrowing_integer_conversion'),
        ])


# Bazel's test summary as `tg test` prints it, after the logs of the failed tests (--test_output=errors).
SUMMARY = """\
FAIL: //b:BTests (Exit 1) (see /private/var/tmp/testlogs/b/BTests/test.log)
==================== Test output for //b:BTests:
//b:BTests: a log line is not a summary line
//c:CTests PASSED
================================================================================
INFO: Build completed, 5 tests FAILED, 120 total actions
//a:ATests                                                               PASSED in 12.3s
//b:BTests                                                               FAILED in 4.0s
  /private/var/tmp/testlogs/b/BTests/test.log
//c:CTests                                                               NO STATUS
//d:DTests                                                               TIMEOUT in 300.0s
//e:ETests                                                     FLAKY, failed in 1 out of 2 in 3.4s
//f:FTests                                                               FAILED TO BUILD
//g:GTests                                                      (cached) PASSED in 0.1s
\x1b[32m//h:HTests\x1b[0m                                                   \x1b[32mPASSED\x1b[0m in 1.0s
@@//i:ITests                                                             PASSED in 1.0s
//j/JTests:JTests                                                        PASSED in 2.0s

Executed 9 out of 10 tests: 5 tests pass, 4 fail locally and 1 was skipped.
"""


class TestSummaryTests(unittest.TestCase):
    """The pre-push hook runs every affected test in one `tg test`; bazel's summary says which of them failed."""

    def test_every_status_is_read_and_the_summary_wins_over_log_lines(self):
        self.assertEqual(tglint.test_summary_statuses(SUMMARY), {
            '//a:ATests': 'PASSED', '//b:BTests': 'FAILED', '//c:CTests': 'NO STATUS', '//d:DTests': 'TIMEOUT',
            '//e:ETests': 'FLAKY', '//f:FTests': 'FAILED TO BUILD', '//g:GTests': 'PASSED', '//h:HTests': 'PASSED',
            '//i:ITests': 'PASSED', '//j/JTests:JTests': 'PASSED',
        })

    def test_a_sharded_test_is_a_test_target_and_its_bundles_are_found(self):
        import tempfile
        with tempfile.TemporaryDirectory() as tmp:
            os.makedirs(os.path.join(tmp, 'p'))
            with open(os.path.join(tmp, 'p', 'BUILD'), 'w') as f:
                f.write('sharded_ios_unit_test(\n    name = "PTests",\n    shards = S,\n)\n')
            self.assertEqual(tglint.test_targets_in_package('p', root=tmp), ['//p:PTests'])
            bin_dir = os.path.join(tmp, 'bin')
            os.makedirs(os.path.join(bin_dir, 'p', 'PTests_shard2.__internal__.__test_bundle'))
            os.makedirs(os.path.join(bin_dir, 'p', 'POtherTests.__internal__.__test_bundle'))
            self.assertEqual([os.path.basename(x) for x in tglint.test_bundle_paths('//p:PTests', [bin_dir])],
                             ['PTests_shard2.__internal__.__test_bundle'])

    def test_labels_compare_in_their_canonical_form(self):
        self.assertEqual(tglint.canonical_label('//j/JTests'), '//j/JTests:JTests')
        self.assertEqual(tglint.canonical_label('@@//a:ATests'), '//a:ATests')
        self.assertEqual(tglint.canonical_label('@//a:ATests'), '//a:ATests')
        self.assertEqual(tglint.canonical_label('//a:ATests'), '//a:ATests')

    def test_a_sharded_test_passes_when_every_shard_passed(self):
        summary = ('//s:STests_shard1   PASSED in 3.0s\n//s:STests_shard2   (cached) PASSED in 3.0s\n'
                   '//t:TTests_shard1   PASSED in 3.0s\n//t:TTests_shard2   FAILED in 3.0s\n')
        self.assertEqual(tglint.failed_test_labels(['//s:STests', '//t:TTests'], summary, 3), ['//t:TTests'])
        self.assertEqual(tglint.failed_test_labels(['//s:STests'], summary, 0), [])

    def test_only_passed_counts_as_passed(self):
        labels = ['//a:ATests', '//b:BTests', '//c:CTests', '//d:DTests', '//e:ETests', '//f:FTests', '//g:GTests',
                  '//j/JTests']
        self.assertEqual(tglint.failed_test_labels(labels, SUMMARY, 3),
                         ['//b:BTests', '//c:CTests', '//d:DTests', '//e:ETests', '//f:FTests'])

    def test_a_flaky_test_fails_even_when_bazel_exits_0(self):
        self.assertEqual(tglint.failed_test_labels(['//a:ATests', '//e:ETests'], SUMMARY, 0), ['//e:ETests'])

    def test_a_passing_run_passes_every_label(self):
        self.assertEqual(tglint.failed_test_labels(['//a:ATests', '//g:GTests'], SUMMARY, 0), [])
        # Exit 0 with no line for a label (a test_suite, or a terse summary): bazel says every test passed.
        self.assertEqual(tglint.failed_test_labels(['//a:ATests', '//z:ZTests'], SUMMARY, 0), [])

    def test_a_label_missing_from_a_failed_run_failed(self):
        self.assertEqual(tglint.failed_test_labels(['//a:ATests', '//z:ZTests'], SUMMARY, 1), ['//z:ZTests'])

    def test_a_failed_run_with_no_failed_label_fails_every_label(self):
        labels = ['//a:ATests', '//b:BTests']
        # Make.py stopped before bazel (an import check), or bazel failed without a summary.
        self.assertEqual(tglint.failed_test_labels(labels, 'PostboxImportCheck: 1 file imports Postbox\n', 1), labels)
        # Every label passed, yet the run failed: nothing to pin it on.
        self.assertEqual(tglint.failed_test_labels(['//a:ATests', '//g:GTests'], SUMMARY, 1),
                         ['//a:ATests', '//g:GTests'])


class RunTestsTests(unittest.TestCase):
    def run_tests(self, labels, returncode=0, output=''):
        self.commands = []

        def run_command(command):
            self.commands.append(command)
            return returncode, output

        with mock.patch('sys.stdout', new_callable=io.StringIO):
            return tglint.run_tests(labels, free_gb=lambda: 200, floor_gb=50, bin_dirs=lambda: [],
                                    run_command=run_command)

    def test_every_label_runs_in_one_tg_test(self):
        failed = self.run_tests(['//a:ATests', '//b:BTests'], 3, SUMMARY)
        self.assertEqual(self.commands, [[os.path.join(tglint.ROOT, 'tools', 'dev', 'tg'), 'test',
                                          '//a:ATests', '//b:BTests']])
        self.assertEqual(failed, ['//b:BTests'])

    def test_above_the_floor_many_labels_still_run_in_one_tg_test(self):
        labels = ['//p:T{}'.format(i) for i in range(20)]
        self.assertEqual(self.run_tests(labels), [])
        self.assertEqual(len(self.commands), 1)
        self.assertEqual(self.commands[0][2:], labels)

    def test_no_labels_runs_nothing(self):
        # `tg test` with no label would run the whole suite.
        self.assertEqual(self.run_tests([]), [])
        self.assertEqual(self.commands, [])

    def test_the_output_is_streamed_and_kept(self):
        out = io.StringIO()
        code = 'import sys; print("//a:ATests  PASSED in 1.0s", flush=True); print("on stderr", file=sys.stderr); sys.exit(3)'
        returncode, output = tglint.run_streaming([sys.executable, '-c', code], out=out)
        self.assertEqual(returncode, 3)
        self.assertIn('//a:ATests  PASSED in 1.0s\n', output)
        self.assertIn('on stderr\n', output)
        self.assertEqual(out.getvalue(), output)


class LowDiskTestBundleTests(unittest.TestCase):
    """Below the soft free-space floor, after the run, the passed targets' test bundles are removed; a failed target
    keeps its bundle."""

    def make_bin(self):
        root = tempfile.mkdtemp(prefix='tglint-bin-')
        self.addCleanup(shutil.rmtree, root, True)
        package = os.path.join(root, 'submodules', 'Foo')
        os.makedirs(os.path.join(package, 'FooTests.__internal__.__test_bundle_archive-root', 'FooTests.xctest'))
        os.makedirs(os.path.join(package, 'FooTests.__internal__.__test_bundle-intermediates'))
        for rel in ['FooTests.__internal__.__test_bundle.zip',
                    'FooTests.__internal__.__test_bundle-intermediates/unprocessed_archive.zip',
                    'FooTests.__internal__.__test_bundle_archive-root/FooTests.xctest/FooTests',
                    'FooTestsLib.a', 'FooTestsBar.__internal__.__test_bundle.zip', 'libFoo.a']:
            with open(os.path.join(package, rel), 'wb') as f:
                f.write(b'x' * 10)
        for dirpath, dirnames, filenames in os.walk(package, topdown=False):
            for f in filenames:
                os.chmod(os.path.join(dirpath, f), 0o444)
            os.chmod(dirpath, 0o555)
        self.addCleanup(lambda: [os.chmod(d, 0o755) for d, _, _ in os.walk(root)])
        return root, package

    def test_paths_match_only_the_targets_bundle(self):
        root, package = self.make_bin()
        names = [os.path.basename(p) for p in tglint.test_bundle_paths('//submodules/Foo:FooTests', [root])]
        self.assertEqual(names, ['FooTests.__internal__.__test_bundle-intermediates',
                                 'FooTests.__internal__.__test_bundle.zip',
                                 'FooTests.__internal__.__test_bundle_archive-root'])

    def run_both(self, returncode, summary, free):
        """FooTests and FooTestsBar in one run."""
        root, package = self.make_bin()
        self.free_checks = []

        def run_command(command):
            return returncode, summary

        def free_gb():
            self.free_checks.append(True)
            return free

        with mock.patch('sys.stdout', new_callable=io.StringIO):
            failed = tglint.run_tests(['//submodules/Foo:FooTests', '//submodules/Foo:FooTestsBar'], free_gb=free_gb,
                                      floor_gb=50, bin_dirs=lambda: [root], run_command=run_command)
        return failed, sorted(os.listdir(package))

    BOTH_PASSED = ('//submodules/Foo:FooTests        PASSED in 1.0s\n'
                   '//submodules/Foo:FooTestsBar     PASSED in 1.0s\n')
    BAR_FAILED = ('//submodules/Foo:FooTests        PASSED in 1.0s\n'
                  '//submodules/Foo:FooTestsBar     FAILED in 1.0s\n')

    def test_low_disk_removes_a_passed_bundle_and_keeps_the_rest(self):
        failed, left = self.run_both(0, self.BOTH_PASSED, 10)
        self.assertEqual(failed, [])
        self.assertEqual(left, ['FooTestsLib.a', 'libFoo.a'])

    def test_compiler_failure_still_blocks_the_push_but_passed_tests_can_be_cleaned(self):
        summary = self.BOTH_PASSED + "Compiler diagnostics: 1 unreviewed, 0 compatibility, 0 host tools. Target: 0.\n"
        failed, left = self.run_both(1, summary, 10)
        self.assertEqual(len(failed), 2)
        self.assertEqual(left, ["FooTestsLib.a", "libFoo.a"])

    def test_unconfirmed_results_stay_available_when_the_gate_fails(self):
        summary = "Compiler diagnostics: 1 unreviewed, 0 compatibility, 0 host tools. Target: 0.\n"
        failed, left = self.run_both(1, summary, 10)
        self.assertEqual(len(failed), 2)
        self.assertIn("FooTests.__internal__.__test_bundle.zip", left)
        self.assertIn("FooTestsBar.__internal__.__test_bundle.zip", left)

    def test_a_failed_target_keeps_its_bundle(self):
        failed, left = self.run_both(3, self.BAR_FAILED, 10)
        self.assertEqual(failed, ['//submodules/Foo:FooTestsBar'])
        self.assertEqual(left, ['FooTestsBar.__internal__.__test_bundle.zip', 'FooTestsLib.a', 'libFoo.a'])

    def test_below_the_floor_the_labels_run_in_batches_cleaned_up_between_them(self):
        """Each batch is its own `tg test`, so the cache guard (and its hard-floor refusal) runs before each batch, and
        the passed bundles of one batch are gone before the next starts."""
        root, package = self.make_bin()
        labels = ['//submodules/Foo:FooTests'] + ['//submodules/Foo:T{}'.format(i) for i in range(9)]
        commands, listings = [], []

        def run_command(command):
            commands.append(command[2:])
            listings.append(sorted(os.listdir(package)))
            return 0, ''.join('{}  PASSED in 1.0s\n'.format(label) for label in command[2:])

        with mock.patch('sys.stdout', new_callable=io.StringIO):
            failed = tglint.run_tests(labels, free_gb=lambda: 10, floor_gb=50, bin_dirs=lambda: [root],
                                      run_command=run_command)
        self.assertEqual(failed, [])
        self.assertEqual(commands, [labels[:tglint.LOW_DISK_TEST_BATCH], labels[tglint.LOW_DISK_TEST_BATCH:]])
        self.assertIn('FooTests.__internal__.__test_bundle.zip', listings[0])
        self.assertNotIn('FooTests.__internal__.__test_bundle.zip', listings[1])

    def test_a_failed_batch_does_not_stop_the_next(self):
        labels = ['//p:T{}'.format(i) for i in range(10)]
        commands = []

        def run_command(command):
            commands.append(command[2:])
            return (1, '') if len(commands) == 1 else (0, '')

        with mock.patch('sys.stdout', new_callable=io.StringIO):
            failed = tglint.run_tests(labels, free_gb=lambda: 10, floor_gb=50, bin_dirs=lambda: [],
                                      run_command=run_command)
        self.assertEqual(len(commands), 2)
        self.assertEqual(failed, labels[:tglint.LOW_DISK_TEST_BATCH])

    def test_a_run_that_failed_without_a_summary_keeps_every_bundle(self):
        failed, left = self.run_both(1, '', 10)
        self.assertEqual(failed, ['//submodules/Foo:FooTests', '//submodules/Foo:FooTestsBar'])
        self.assertIn('FooTests.__internal__.__test_bundle.zip', left)
        self.assertIn('FooTestsBar.__internal__.__test_bundle.zip', left)

    def test_enough_disk_keeps_every_bundle(self):
        failed, left = self.run_both(0, self.BOTH_PASSED, 200)
        self.assertIn('FooTests.__internal__.__test_bundle.zip', left)
        self.assertIn('FooTestsBar.__internal__.__test_bundle.zip', left)
        # Once before the run (one run or batches) and once after it (remove the bundles or not).
        self.assertEqual(len(self.free_checks), 2)


if __name__ == '__main__':
    unittest.main()
