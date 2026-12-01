"""Every ios_test_runner runs on the simulator test_simulator.bzl names (tools/dev/set-test-simulator.py)."""
import importlib.util
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
spec = importlib.util.spec_from_file_location("set_test_simulator", ROOT / "tools/dev/set-test-simulator.py")
set_test_simulator = importlib.util.module_from_spec(spec)
spec.loader.exec_module(set_test_simulator)

UPSTREAM = '''load("@build_bazel_rules_swift//swift:swift.bzl", "swift_library")
load(
    "@build_bazel_rules_apple//apple/testing/default_runner:ios_test_runner.bzl",
    "ios_test_runner",
)

ios_test_runner(
    name = "ARunner",
    device_type = "iPhone 17",
    os_version = "26.5",
)

ios_test_runner(
    name = "BRunner",
    device_type = "iPhone 18 Pro",
    os_version = "27.0",
)
'''


class TestSimulatorTests(unittest.TestCase):
    def test_no_build_file_pins_its_own_simulator(self):
        drift = set_test_simulator.rewrite(ROOT, check=True)
        self.assertEqual(drift, [], "run tools/dev/set-test-simulator.py")

    def test_rewrite_uses_the_constants_and_adds_the_load_once(self):
        new = set_test_simulator.rewrite_text(UPSTREAM, "iPhone 17")
        self.assertEqual(new.count(set_test_simulator.LOAD), 1)
        self.assertNotIn('os_version = "', new)
        self.assertIn("device_type = TEST_SIMULATOR_DEVICE", new)
        # A device named on purpose stays; only its OS follows the installed runtime.
        self.assertIn('device_type = "iPhone 18 Pro",\n    os_version = TEST_SIMULATOR_OS', new)
        # The load goes after the multi-line load, not inside it.
        self.assertIn('    "ios_test_runner",\n)\n' + set_test_simulator.LOAD + "\n", new)
        self.assertEqual(set_test_simulator.rewrite_text(new, "iPhone 17"), new)

    def test_a_file_without_literals_is_unchanged(self):
        text = 'load("//x:y.bzl", "z")\n\nfoo(name = "a")\n'
        self.assertEqual(set_test_simulator.rewrite_text(text, "iPhone 17"), text)

    def test_the_default_device_is_read_from_the_bzl(self):
        self.assertTrue(set_test_simulator.default_device(ROOT))


if __name__ == "__main__":
    unittest.main()
