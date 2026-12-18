import contextlib
import io
import json
from pathlib import Path
import subprocess
import sys
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import apple_api
import quality
import reviews
import tglint


class SnapshotTests(unittest.TestCase):
    def check(self, name, before, after, patch, diagnostic, entries=()):
        def git(*args):
            if args[0] == "rev-parse":
                return args[-1].split("^")[0].encode()
            if args[0] == "diff":
                return (name + "\0" if "-z" in args else patch).encode()
            if args[0] == "ls-tree":
                return b"tools/dev/lint/reviewed.json\n"
            if args[-1] == "HEAD:tools/dev/lint/reviewed.json":
                return json.dumps(entries).encode()
            if args[-1] == "HEAD:" + name:
                return after.encode()
            if args[-1] == "origin/main:" + name:
                return before.encode()
            self.fail(args)

        def run(cmd, cwd, **kwargs):
            if cmd[0] == "gitleaks":
                return subprocess.CompletedProcess(cmd, 0)
            text = (Path(cwd) / name).read_text()
            return subprocess.CompletedProcess(cmd, 1, stdout=json.dumps(diagnostic(text)))

        with mock.patch.object(quality, "git", side_effect=git), mock.patch.object(
                quality.shutil, "which", side_effect=lambda t: t), mock.patch.object(
                quality.subprocess, "run", side_effect=run), mock.patch.object(
                sys, "argv", ["quality"]), contextlib.redirect_stdout(io.StringIO()) as output:
            return quality.main(), output.getvalue()

    def test_deleting_import_causes_error_on_retained_line(self):
        def lint(src):
            return [] if "import os" in src else [
                {"code": "F821", "location": {"row": 1}, "message": "Undefined name os"}]
        result, output = self.check("x.py", "import os\nos.getcwd()\n", "os.getcwd()\n",
                                    "@@ -1 +0,0 @@\n-import os\n", lint)
        self.assertEqual(result, 1)
        self.assertIn("F821", output)

    def test_changed_import_breaks_unchanged_line(self):
        def lint(src):
            return [] if "import os" in src else [
                {"code": "F821", "location": {"row": 2}, "message": "Undefined name os"}]
        result, _ = self.check("x.py", "import os\nos.getcwd()\n", "import sys\nos.getcwd()\n",
                               "@@ -1 +1 @@\n-import os\n+import sys\n", lint)
        self.assertEqual(result, 1)

    def test_old_diagnostic_shifted_by_deletion_stays_out(self):
        def lint(src):
            return [{"line": len(src.splitlines()), "level": "warning", "code": 2086, "message": "Quote"}]
        result, output = self.check("x.sh", "# old\necho $a\n", "echo $a\n",
                                    "@@ -1 +0,0 @@\n-# old\n", lint)
        self.assertEqual(result, 0)
        self.assertNotIn("SC2086", output)

    def test_committed_exception_reopens_when_guard_changes(self):
        def lint(src):
            return [{"code": "S603", "location": {"row": 2}, "message": "check"}]
        safe = "# trusted\nrun()\n"
        entry = dict(path="x.py", line=2, rule="ruff:S603", reason="fixed binary",
                     sha256=reviews.fingerprint(safe.splitlines(), 2))
        _, output = self.check("x.py", "", safe, "@@ -0,0 +1,2 @@\n+# trusted\n+run()\n", lint, [entry])
        self.assertNotIn("S603", output)
        _, output = self.check("x.py", safe, "# changed\nrun()\n",
                               "@@ -1 +1 @@\n-# trusted\n+# changed\n", lint, [entry])
        self.assertIn("S603", output)

    def test_swift_review_reopens_when_guard_changes_or_moves(self):
        entry = dict(path="A.swift", rule="synchronous_main_dispatch", line=2,
                     sha256=reviews.fingerprint(["guard", "sync()"], 2))
        for lines, changed in [(["new guard", "sync()"], {1}), (["sync()"], set())]:
            violation = dict(path="A.swift", line=len(lines), severity="warning", rule_id=entry["rule"])
            with mock.patch.object(reviews, "read", return_value=[entry]):
                self.assertEqual(tglint.filter_violations(
                    [violation], {"A.swift": changed}, {"A.swift": lines}), [violation])

    def test_no_snapshot_review_means_no_waivers(self):
        self.assertEqual(reviews.committed(lambda *args: b"", "HEAD"), [])

    def test_config_must_match_tip_before_swiftlint(self):
        with mock.patch.object(tglint, "git", return_value="other"), mock.patch.object(
                tglint, "run_swiftlint") as lint, self.assertRaisesRegex(RuntimeError, "swiftlint.yml"):
            tglint.lint_changed({"A.swift": {1}}, "HEAD")
        lint.assert_not_called()

    def test_decoder_and_ios_tests_are_not_silently_ignored(self):
        for name in ("NanogramDecoderService/main.swift", "Tests/Test.swift"):
            self.assertIn(name, apple_api.collect([name + ":4:5: warning: 'old' is deprecated"]))

    def test_category(self):
        for name in ("Shader.metal", "codec.cc", "decoder.cxx"):
            self.assertEqual(quality.category(name), "code")
        self.assertIsNone(quality.category("signing/helper.py"))

    def test_deleting_workflow_directive_triggers_both_checks(self):
        workflow = ".github/workflows/check.yml"

        def git(*args):
            if args[0] == "rev-parse":
                return args[-1].split("^")[0].encode()
            if args[0] == "diff":
                return (workflow + "\0" if "-z" in args else "@@ -1 +0,0 @@\n-permissions: {}\n").encode()
            if args[0] == "ls-tree":
                return b""
            if args[-1] == "HEAD:" + workflow:
                return b"jobs: {}\n"
            self.fail(args)

        findings = [dict(ident="unsafe", determinations=dict(severity="High", confidence="High"))]
        with mock.patch.object(quality, "git", side_effect=git), mock.patch.object(
                quality.shutil, "which", side_effect=lambda t: t), mock.patch.object(
                quality.subprocess, "run", return_value=subprocess.CompletedProcess(
                    [], 0, stdout=json.dumps(findings))) as run, mock.patch.object(
                sys, "argv", ["quality"]), contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(quality.main(), 1)
        self.assertEqual([call.args[0][0] for call in run.call_args_list], ["actionlint", "zizmor"])

    def test_multiple_hunks_map_to_old_source(self):
        patch = "@@ -0,0 +1,2 @@\n+x\n+y\n@@ -3,3 +4,0 @@\n-a\n-b\n-c\n@@ -8 +7,2 @@\n-z\n+u\n+v\n"
        self.assertEqual([quality.base_row(patch, i) for i in (3, 4, 5, 6, 9)], [1, 2, 6, 7, 9])

    def test_deletion_only_swift_file_reaches_reviews(self):
        patch = "--- a/A.swift\n+++ b/A.swift\n@@ -1 +0,0 @@\n-guard\n"
        with mock.patch.object(tglint, "git", side_effect=[patch, ""]):
            self.assertEqual(tglint.changed_lines_ours("old", "new", patches=[]), {"A.swift": set()})

    def test_lintable_paths_stay_inside_checkout(self):
        for path in ("../A.swift", "/absolute.swift", "source/../../A.swift"):
            self.assertFalse(tglint.is_lintable(path))

    def test_swift_snapshot_normalizes_final_newline_before_review(self):
        rows = ["if !Thread.isMainThread {", "    DispatchQueue.main.sync { print(1) }", "}"]
        entries = [dict(path="A.swift", line=2, rule="synchronous_main_dispatch", reason="guarded",
                        sha256=reviews.fingerprint(rows, 2))]
        violation = dict(path="A.swift", line=2, severity="warning", rule_id=entries[0]["rule"])
        with mock.patch.object(tglint, "git", side_effect=[
                Path(tglint.CONFIG).read_text(), "reviewed.json", json.dumps(entries), "\n".join(rows) + "\n"
        ]), mock.patch.object(tglint, "run_swiftlint", return_value=[violation]):
            self.assertEqual(tglint.lint_changed({"A.swift": {2}}, "HEAD"), [])
