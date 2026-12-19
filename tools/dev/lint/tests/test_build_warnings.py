import io
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import build_warnings as gate


class GateTests(unittest.TestCase):
    def check(self, text, expected):
        out = io.StringIO()
        report = io.StringIO()
        self.assertEqual(gate.check(io.StringIO(text), out, report), expected, report.getvalue())
        self.assertEqual(out.getvalue(), text)
        return report.getvalue()

    def test_all_modules(self):
        for name in ["submodules/Core/A.swift", "third-party/Core/A.mm", "external/pkg/A.h",
                     "bazel-out/bin/Generated.c", "Watch/K.swift", "/workspace/build/lib.cc"]:
            with self.subTest(name=name):
                line = name + ":12:7: warning: possible race\n"
                report = self.check(line * 2, 1)
                self.assertIn("1 unreviewed", report)

    def test_other_tools(self):
        for text in ("libpng warning: invalid depth", "ld: warning: duplicate library", "clang: warning: invalid option",
                     "warning: field `x` is never read", "foo.swift:3: warning: missing",
                     "<unknown>:0: warning: unsafe conformance", "error: module failed"):
            self.check(text + "\n", 1)

    def test_does_not_flag_notes_summary_or_source_excerpt(self):
        self.check("INFO: 8 warnings\n  |  `- warning: copy\nfoo.m:1:1: note: hello\n", 0)

    def test_ansi_and_unicode(self):
        self.check("\033[1mfoo.swift:5:4: \033[33mwarning: café\033[0m\n", 1)

    def test_reviewed_hosts_only(self):
        line = ("external/swift_argument_parser+/Sources/ArgumentParser/Usage/DumpHelpGenerator.swift:209:15: "
                "warning: 'customDeprecated' is deprecated: Use custom instead. [#DeprecatedDeclaration]\n")
        self.assertIn("1 host", self.check(line, 0))
        self.check(line.replace("warning:", "error:"), 1)
        self.check(line.replace("209:", "210:"), 1)
        self.check(line + "x.swift:20:1: warning: unrelated\n", 1)

    def test_own_debt_is_explicit_and_bound_to_source(self):
        line = ("submodules/Geocoding/Sources/Geocoding.swift:10:17: warning: 'placemark' was deprecated in iOS 26.0: "
                "Use location, address and addressRepresentations instead [#DeprecatedDeclaration]\n")
        self.assertIn("1 compatibility", self.check(line, 0))
        self.check(line.replace("10:", "20:"), 1)
        self.check(line.replace("placemark", "address"), 1)
        self.check(line.replace(": warning:", ": error:"), 1)
        self.assertFalse(gate.compatibility(line.strip(), Path("/does-not-exist")))


    def test_gate_precedes_installation_and_upload(self):
        script = (gate.ROOT / "tools/dev/tg").read_text()
        self.assertIn("set -euo pipefail", script)
        for name in ("cmd_build", "cmd_test", "cmd_device"):
            body = script.split(name + "() {", 1)[1].split("\n}", 1)[0]
            self.assertIn("checked_make ", body)
        for name in ("watch_xcodebuild", "watch_tlottie"):
            body = script.split(name + "() {", 1)[1].split("\n}", 1)[0]
            self.assertIn("build_warnings.py", body)
        release = script.split("cmd_testflight() {", 1)[1].split("\n}", 1)[0]
        self.assertLess(release.index("cmd_device "), release.index("archive_dsyms "))
