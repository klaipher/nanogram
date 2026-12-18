import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import quality


class QualityTests(unittest.TestCase):
    def test_changed_lines_only(self):
        patch = "@@ -1,2 +1,3 @@\n-one\n+one\n+two\n+three\n@@ -30 +31 @@\n-x\n+++value\n@@ -32 +33,0 @@\n-end\n"
        lines, added = quality.hunks(patch)
        self.assertEqual(lines, {1, 2, 3, 31})
        self.assertEqual(added, ["one", "two", "three", "++value"])

    def test_scripts_and_sources_only(self):
        for name in ("tools/dev/tg", "tools/dev/lint/pre-push", "tools/dev/check.py", "p/A.mm", "p/A.swift", ".github/workflows/test.yml"):
            self.assertTrue(quality.category(name))
        for name in ("signing/Private.p8", "fixture.mp4", ".env", "temp/unknown", "p/a.png"):
            self.assertFalse(quality.category(name))

    def test_fail_closed_when_required_tools_are_missing(self):
        self.assertTrue(quality.unavailable({"ruff"}, required=True))
        self.assertFalse(quality.unavailable({"ruff"}, required=False))
        self.assertFalse(quality.unavailable(set(), required=True))

    def test_ruff_confidence(self):
        for rule in ("invalid-syntax", "F821", "F631", "F823", "S506"):
            self.assertTrue(quality.blocking_python(rule))
        for rule in ("S101", "PERF401", "B007", "S603"):
            self.assertFalse(quality.blocking_python(rule))
