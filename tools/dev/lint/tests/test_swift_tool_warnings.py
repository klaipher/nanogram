"""Bazel's external tools must never acquire a blanket diagnostic exemption."""
import contextlib
import io
import json
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[4]
sys.path.insert(0, str(ROOT / "tools/dev/lint"))
import apple_api

PARSER = "external/swift_argument_parser+/Sources/ArgumentParser/"
LABEL = (PARSER + "Parsable Types/ParsableArguments.swift:76:8: warning: "
         "'_errorLabel' is deprecated: Use _errorPrefix instead. [#DeprecatedDeclaration]")
CUSTOM = (PARSER + "Usage/DumpHelpGenerator.swift:209:15: warning: "
          "'customDeprecated' is deprecated: Use custom instead. [#DeprecatedDeclaration]")
SYMBOL = ("external/rules_swift++http_archive+com_github_apple_swift_docc_symbolkit/Sources/SymbolKit/"
          "UnifiedSymbolGraph/UnifiedSymbolGraph+Encodable.swift:44:30: warning: 'relationships' is deprecated: "
          "Use unifiedRelationships and orphanRelationships instead [#DeprecatedDeclaration]")


class SwiftToolWarningsTests(unittest.TestCase):
    def audit(self, *lines):
        with tempfile.TemporaryDirectory() as tmp:
            log, baseline = Path(tmp) / "build.log", Path(tmp) / "before.json"
            log.write_text("\n".join(lines))
            baseline.write_text("{}")
            out = io.StringIO()
            with patch.object(sys, "argv", ["api-audit", "--strict", "--compare", str(baseline), "--log", str(log)]), contextlib.redirect_stdout(out):
                status = apple_api.main()
            return status, out.getvalue()

    def test_reviewed_warnings_are_visible_and_deduplicated(self):
        linked = CUSTOM.replace("DeprecatedDeclaration", "\x1b]8;;https://docs.swift.org/\x1b\\DeprecatedDeclaration\x1b]8;;\x1b\\")
        status, report = self.audit(LABEL, CUSTOM, linked, SYMBOL)
        self.assertEqual(status, 0)
        self.assertIn("3 reviewed, 0 unreviewed", report)
        for line in (LABEL, CUSTOM, SYMBOL):
            self.assertEqual(report.count(line), 1)

    def test_same_site_or_symbol_is_not_enough(self):
        for line in (LABEL.replace("76:8", "77:8"), LABEL.replace("76:8", "76:9"),
                     CUSTOM.replace("warning:", "error:"), CUSTOM.replace("instead.", "instead!"),
                     SYMBOL.replace("SymbolKit/", "Fork/"), LABEL.replace("swift_argument_parser+", "other+"),
                     CUSTOM.replace("warning:", "fatal error:"), "/bazel/execroot/_main/" + SYMBOL,
                     PARSER + "Usage/A.swift:1:2: warning: unused binding"):
            with self.subTest(line=line):
                status, report = self.audit(line)
                self.assertEqual(status, 1)
                self.assertIn(line, report)

    def test_source_changes_or_ambiguous_pins_expire_reviews(self):
        from swift_tool_warnings import reviewed
        lock = json.loads((ROOT / "MODULE.bazel.lock").read_text())["registryFileHashes"]
        self.assertFalse(reviewed({}))
        for module, line in (("swift_argument_parser", LABEL), ("rules_swift", SYMBOL)):
            key = next(key for key in lock if f"/{module}/" in key and key.endswith("/source.json"))
            self.assertNotIn(line, reviewed({**lock, key: "changed"}))
            self.assertNotIn(line, reviewed({**lock, key.replace("source.json", "MODULE.bazel"): "changed"}))
            changed = key.rsplit("/", 2)[0] + "/new/source.json"
            self.assertNotIn(line, reviewed({**lock, changed: lock[key]}))

    def test_local_deprecations_still_fail(self):
        status, report = self.audit(LABEL, "submodules/" + LABEL)
        self.assertEqual(status, 1)
        self.assertIn("+1 submodules/", report)
