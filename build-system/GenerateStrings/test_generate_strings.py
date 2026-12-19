import re
import tempfile
import unittest
from pathlib import Path

from GenerateStrings import Entry, PositionalArgument, generate


class GeneratedFormattingTests(unittest.TestCase):
    def test_only_referenced_arities_are_emitted(self):
        argument = PositionalArgument(0, "@")
        entries = [
            Entry("plain", False, []),
            Entry("one", False, [argument]),
            Entry("plural", True, [argument] * 2),
            Entry("four", False, [argument] * 4),
            Entry("another", False, [argument] * 4),
        ]
        with tempfile.TemporaryDirectory() as folder:
            source = Path(folder) / "Strings.m"
            generate(str(source.with_suffix(".h")), str(source), str(source.with_suffix(".data")), entries)
            text = source.read_text()
        definitions = re.findall(r"static _FormattedString \* _Nonnull getFormatted(\d+)\(", text)
        calls = re.findall(r"return getFormatted(\d+)\(", text)
        self.assertEqual(definitions, ["1", "4"])
        self.assertEqual(calls, ["1", "4", "4"])
        self.assertIn("return getPluralizedIndirect", text)
