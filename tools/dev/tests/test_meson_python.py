"""The pinned Meson interpreter stays consistent (pure Python, no network)."""
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "native"))
import check_meson_python as cmp  # noqa: E402


class MesonPythonTests(unittest.TestCase):
    def test_repo_pins_are_consistent(self):
        self.assertEqual(cmp.check(), [])

    def test_old_python_for_new_meson_is_reported(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            for rel in ("build-system/python/meson_python.bzl", "MODULE.bazel", "third-party/dav1d/BUILD"):
                (root / rel).parent.mkdir(parents=True, exist_ok=True)
                (root / rel).write_text((cmp.ROOT / rel).read_text())
            bzl = root / "build-system/python/meson_python.bzl"
            bzl.write_text(bzl.read_text().replace('PYTHON = "3.13.18"', 'PYTHON = "3.9.20"'))
            self.assertTrue(any("needs Python >= 3.10" in p for p in cmp.check(root)))


if __name__ == "__main__":
    unittest.main()
