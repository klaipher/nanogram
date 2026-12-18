"""Formatting icons should not override drawing and measurement in every view."""
from pathlib import Path
import re
import unittest

RUNTIME = Path(__file__).resolve().parents[3] / "submodules/UIKitRuntimeUtils/Source/UIKitRuntimeUtils"


class MenuOverrideTests(unittest.TestCase):
    def test_no_process_wide_text_hooks_for_menu_icons(self):
        hooks = re.compile(
            r"swizzleInstanceMethodOfClass:\s*\[(?:UILabel|NSString) class\]\s*"
            r"currentSelector:\s*@selector\((sizeWithAttributes:|drawTextInRect:|setFrame:|layoutSubviews|setTextColor:)\)"
        )
        for path in RUNTIME.glob("*.m"):
            with self.subTest(path=path.name):
                self.assertEqual(hooks.findall(path.read_text()), [])
