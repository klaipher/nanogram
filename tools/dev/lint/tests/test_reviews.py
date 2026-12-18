from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import reviews


class ReviewedFindingTests(unittest.TestCase):
    def test_only_this_rule_at_this_unchanged_site(self):
        source = ["guard safe", "call()", "return"]
        entries = [dict(path="A.swift", line=2, rule="check", sha256=reviews.fingerprint(source, 2))]
        self.assertTrue(reviews.reviewed(entries, "A.swift", "check", 2, source))
        self.assertFalse(reviews.reviewed(entries, "A.swift", "another", 2, source))
        self.assertFalse(reviews.reviewed(entries, "B.swift", "check", 2, source))
        self.assertFalse(reviews.reviewed(entries, "A.swift", "check", 3, source))
        self.assertFalse(reviews.reviewed(entries, "A.swift", "check", 2, ["unguarded", "call()", "return"]))

    def test_workflow_review_expires_on_any_change(self):
        lines = ["on:"] + ["x"] * 60
        entries = [dict(path="a.yml", line=1, rule="trigger", sha256=reviews.fingerprint(lines, 1, whole_file=True))]
        self.assertTrue(reviews.reviewed(entries, "a.yml", "trigger", 1, lines, whole_file=True))
        self.assertFalse(reviews.reviewed(entries, "a.yml", "trigger", 1, lines + ["checkout"], whole_file=True))
